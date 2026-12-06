#!/usr/bin/env python3
"""Merge public rule sources + local k4reon additions into build/*.

sources.json schema:
  "<group>": {
    "domains": [ {"url": "...", "format": "plain|loon|v2fly|mrs"} ],
    "ipcidr":  [ {"url": "...", "format": "plain|loon|mrs"} ],
    "exclude_groups": ["youtube", "..."]   # optional, see below
  }

Duplicate handling:
  * a subdomain/subnet already covered by its parent in the same list is
    dropped (mihomo '+.' suffix rules cover subdomains too);
  * exclude_groups names groups whose rules come earlier in the profile,
    so this group's copies of those entries would never match. Dropping
    them only removes dead data, it does not change routing.

Formats:
  plain  - one domain/CIDR per line
  loon   - DOMAIN, DOMAIN-SUFFIX, IP-CIDR, ...
  v2fly  - v2fly domain lists (include:/full:/keyword:)
  mrs    - mihomo binary rule-set; converted via $MIHOMO_BIN
"""
import hashlib
import ipaddress
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
CACHE = os.path.join(BUILD, "cache")
UA = {"User-Agent": "k4reon-mrs-build/1.1"}
V2FLY_BASE = "https://raw.githubusercontent.com/v2fly/domain-list-community/master/data/"
DOMAIN_RE = re.compile(r"^[a-z0-9]([a-z0-9_-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9_-]*[a-z0-9])?)+$")
MIHOMO = os.environ.get("MIHOMO_BIN", "")


def load_denylist():
    path = os.path.join(ROOT, "rules", "denylist.txt")
    if not os.path.exists(path):
        return []
    return [l.strip().lower() for l in open(path, encoding="utf-8")
            if l.strip() and not l.strip().startswith("#")]


DENY = load_denylist()


def fetch_bytes(url):
    key = hashlib.sha1(url.encode()).hexdigest()
    path = os.path.join(CACHE, key)
    if os.path.exists(path) and time.time() - os.path.getmtime(path) < 6 * 3600:
        return open(path, "rb").read()
    last = None
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers=UA)
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
            open(path, "wb").write(data)
            return data
        except Exception as e:
            last = e
            if attempt < 2:
                time.sleep(1 + attempt)
    raise last


def fetch_text(url):
    return fetch_bytes(url).decode("utf-8", "replace")


def normalize_domain(value, use_deny=False):
    d = value.strip().lower().rstrip(".")
    if not d:
        return None
    if d.startswith("+."):
        d = d[2:]
    if d.startswith("*."):
        d = d[2:]
    if d.startswith("."):
        d = d[1:]
    if not d or "/" in d or "*" in d or " " in d:
        return None
    if not DOMAIN_RE.match(d):
        return None
    if d in ("localhost", "local"):
        return None
    try:
        ipaddress.ip_address(d)
        return None  # an IP, not a domain
    except ValueError:
        pass
    if use_deny and any(x in d for x in DENY):
        return None
    return d


def normalize_cidr(value):
    try:
        net = ipaddress.ip_network(value.strip(), strict=False)
    except ValueError:
        return None
    if net.version == 6:
        return None  # ipv6: false in router config
    return str(net)


def load_excludes(group, kind):
    """Optional rules/<group>/<kind>-exclude.txt.

    Entries listed there are removed from the merged set. For ipcidr a found
    network is dropped when it is fully inside an excluded network, so a bad
    parent range also filters narrower leftovers from upstream lists.
    """
    name = "domains-exclude.txt" if kind == "domain" else "ipcidr-exclude.txt"
    path = os.path.join(ROOT, "rules", group, name)
    if not os.path.exists(path):
        return set(), []
    domains, nets = set(), []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if kind == "domain":
            d = normalize_domain(line)
            if d:
                domains.add(d)
        else:
            c = normalize_cidr(line)
            if c:
                nets.append(ipaddress.ip_network(c))
    return domains, nets


def parse_plain(text, kind):
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.startswith("//"):
            continue
        yield line


def parse_loon(text, kind):
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        # Some sources publish the same syntax as a YAML payload list:
        #   - DOMAIN-SUFFIX,example.com
        if line.startswith("- "):
            line = line[2:].strip()
        parts = line.split(",")
        head = parts[0]
        if kind == "domain":
            if head in ("DOMAIN-SUFFIX", "DOMAIN") and len(parts) > 1:
                yield parts[1]
            elif head == "DOMAIN-WILDCARD" and len(parts) > 1:
                yield parts[1].lstrip("*.")
        else:
            if head == "IP-CIDR" and len(parts) > 1:
                yield parts[1]
            elif head == "IP-CIDR6":
                continue


def parse_v2fly(text, depth=0, seen=None):
    seen = seen if seen is not None else set()
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.startswith("//"):
            continue
        parts = line.split()
        token, attrs = parts[0], parts[1:]
        if "@ads" in attrs or "@cn" in attrs:
            continue
        if token.startswith("include:"):
            if depth >= 5:
                continue
            name = token[len("include:"):]
            if name in seen:
                continue
            seen.add(name)
            try:
                yield from parse_v2fly(fetch_text(V2FLY_BASE + name), depth + 1, seen)
            except Exception as e:
                print(f"  ! v2fly include {name}: {e}", file=sys.stderr)
            continue
        if token.startswith(("keyword:", "regexp:")):
            continue
        if token.startswith("full:"):
            yield token[len("full:"):]
        else:
            yield token


def mrs_to_text(url, behavior):
    if not MIHOMO:
        raise RuntimeError("MIHOMO_BIN is not set; needed for mrs sources")
    key = hashlib.sha1(f"{behavior}:{url}".encode()).hexdigest()
    src = os.path.join(CACHE, key + ".mrs")
    dst = os.path.join(CACHE, key + ".txt")
    if not os.path.exists(dst):
        if not os.path.exists(src):
            open(src, "wb").write(fetch_bytes(url))
        subprocess.run([MIHOMO, "convert-ruleset", behavior, "mrs", src, dst],
                       check=True, capture_output=True)
    return open(dst, encoding="utf-8").read()


def collect(group, cfg, kind):
    found = set()
    sources = cfg.get("domains" if kind == "domain" else "ipcidr", [])
    for src in sources:
        url, fmt = src["url"], src["format"]
        print(f"  [{group}/{kind}] {fmt}: {url}")
        try:
            if fmt == "mrs":
                text = mrs_to_text(url, kind)
                items = parse_plain(text, kind)
            else:
                text = fetch_text(url)
                if fmt == "plain":
                    items = parse_plain(text, kind)
                elif fmt == "loon":
                    items = parse_loon(text, kind)
                elif fmt == "v2fly":
                    items = parse_v2fly(text)
                else:
                    print(f"  ! unknown format {fmt}", file=sys.stderr)
                    continue
            for item in items:
                val = normalize_domain(item, use_deny=(group == "games")) if kind == "domain" else normalize_cidr(item)
                if val:
                    found.add(val)
        except Exception as e:
            print(f"  ! failed {url}: {e}", file=sys.stderr)

    local = os.path.join(ROOT, "rules", group, "domains.txt" if kind == "domain" else "ipcidr.txt")
    if os.path.exists(local):
        for item in parse_plain(open(local, encoding="utf-8").read(), kind):
            val = normalize_domain(item, use_deny=False) if kind == "domain" else normalize_cidr(item)
            if val:
                found.add(val)

    return found


def iter_parents(domain):
    labels = domain.split(".")
    return (".".join(labels[i:]) for i in range(1, len(labels)))


def dedupe_domains(found):
    # '+.x' covers y.x too, so a subdomain entry with its parent in the same
    # list is redundant.
    return {d for d in found if not any(p in found for p in iter_parents(d))}


def dedupe_nets(found):
    nets = sorted((ipaddress.ip_network(c) for c in found), key=lambda n: n.prefixlen)
    kept = []
    for net in nets:
        if any(net.subnet_of(k) for k in kept):
            continue
        kept.append(net)
    return {str(n) for n in kept}


def exclude_covered(found, refs, kind):
    # Drop entries already matched by an earlier group's rule-set.
    if kind == "domain":
        return {d for d in found
                if d not in refs and not any(p in refs for p in iter_parents(d))}
    ref_nets = [ipaddress.ip_network(c) for c in refs]
    return {c for c in found
            if not any(ipaddress.ip_network(c).subnet_of(n) for n in ref_nets)}


def write_list(group, kind, found):
    if not found:
        return 0
    out = os.path.join(BUILD, f"{group}-domains.txt" if kind == "domain" else f"{group}-ip.txt")
    lines = sorted(found)
    if kind == "domain":
        # mihomo domain mrs: '+.' means suffix, plain means exact.
        # All merged lists are category suffixes, so make them suffix rules.
        lines = ["+." + x for x in lines]
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(f"  [{group}] {kind}: {len(found)} -> {os.path.basename(out)}")
    return len(found)


def main():
    os.makedirs(CACHE, exist_ok=True)
    cfg = json.load(open(os.path.join(ROOT, "sources.json"), encoding="utf-8"))
    print("Merging sources:")
    data = {}
    for group, groupsrc in cfg.items():
        for kind in ("domain", "ipcidr"):
            data[(group, kind)] = collect(group, groupsrc, kind)

    # 1. Same-list redundancy: entry already covered by its parent in the list.
    for (group, kind), found in list(data.items()):
        before = len(found)
        data[(group, kind)] = dedupe_domains(found) if kind == "domain" else dedupe_nets(found)
        removed = before - len(data[(group, kind)])
        if removed:
            print(f"  [{group}] {kind}: deduplicated {removed}")

    # 2. Cross-list duplicates: exclude_groups lists rule-sets that appear
    # earlier in the profile, so their entries would shadow this group.
    for group, groupsrc in cfg.items():
        ref_groups = groupsrc.get("exclude_groups", [])
        if not ref_groups:
            continue
        for kind in ("domain", "ipcidr"):
            refs = set()
            for ref in ref_groups:
                refs |= data.get((ref, kind), set())
            if not refs:
                continue
            before = len(data[(group, kind)])
            data[(group, kind)] = exclude_covered(data[(group, kind)], refs, kind)
            removed = before - len(data[(group, kind)])
            if removed:
                print(f"  [{group}] {kind}: excluded {removed} covered by {', '.join(ref_groups)}")

    # 3. Explicit per-group exclusion files (rules/<group>/<kind>-exclude.txt).
    for group, _ in cfg.items():
        for kind in ("domain", "ipcidr"):
            ex_domains, ex_nets = load_excludes(group, kind)
            if not ex_domains and not ex_nets:
                continue
            before = len(data[(group, kind)])
            if kind == "domain":
                data[(group, kind)] -= ex_domains
            else:
                data[(group, kind)] = {c for c in data[(group, kind)]
                                       if not any(ipaddress.ip_network(c).subnet_of(n) for n in ex_nets)}
            removed = before - len(data[(group, kind)])
            if removed:
                print(f"  [{group}] {kind}: excluded {removed} by file")

    for group, _ in cfg.items():
        for kind in ("domain", "ipcidr"):
            write_list(group, kind, data[(group, kind)])
    # custom group has only local classical rules; no merge
    print("Done.")


if __name__ == "__main__":
    main()
