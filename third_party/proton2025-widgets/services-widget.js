
(function(){"use strict";function updateWidgetsSectionVisibility(){const section=document.querySelector(".proton-widgets-section");if(!section)return;const servicesWidget=section.querySelector(".proton-services-widget");const tempWidget=section.querySelector(".proton-temp-widget");const isVisible=(el)=>{if(!el)return false;if(el.style&&el.style.display==="none")return false;if(typeof window.getComputedStyle==="function"){return window.getComputedStyle(el).display!=="none";}
return true;};const servicesVisible=isVisible(servicesWidget);const tempVisible=isVisible(tempWidget);section.style.display=servicesVisible||tempVisible?"":"none";}
window.updateWidgetsSectionVisibility=updateWidgetsSectionVisibility;class ProtonServicesWidget{constructor(){this.services=this.loadServices();this.categories={custom:{icon:"⭐",priority:0},network:{icon:"🌐",priority:1},security:{icon:"🛡️",priority:2},vpn:{icon:"🔒",priority:3},adblock:{icon:"🚫",priority:4},system:{icon:"⚙️",priority:5},other:{icon:"📦",priority:99},};this.knownServices={dnsmasq:{category:"network",icon:"🌐"},network:{category:"network",icon:"🔌",daemon:false},odhcpd:{category:"network",icon:"📡"},uhttpd:{category:"network",icon:"🌍"},nginx:{category:"network",icon:"🌍"},squid:{category:"network",icon:"🦑"},firewall:{category:"security",icon:"🔥",daemon:false},dropbear:{category:"security",icon:"🔐"},openssh:{category:"security",icon:"🔐"},sshd:{category:"security",icon:"🔐"},openvpn:{category:"vpn",icon:"🔒"},wireguard:{category:"vpn",icon:"🔒",daemon:false},zerotier:{category:"vpn",icon:"🔒"},tailscale:{category:"vpn",icon:"🔒"},shadowsocks:{category:"vpn",icon:"🔒"},v2ray:{category:"vpn",icon:"🔒"},xray:{category:"vpn",icon:"🔒"},clash:{category:"vpn",icon:"🔒"},passwall:{category:"vpn",icon:"🔒"},passwall2:{category:"vpn",icon:"🔒"},ssr:{category:"vpn",icon:"🔒"},trojan:{category:"vpn",icon:"🔒"},singbox:{category:"vpn",icon:"🔒"},"sing-box":{category:"vpn",icon:"🔒"},podkop:{category:"vpn",icon:"🔒",daemon:false},adblock:{category:"adblock",icon:"🚫"},adguardhome:{category:"adblock",icon:"🛡️"},pihole:{category:"adblock",icon:"🕳️"},cron:{category:"system",icon:"⏰"},sysntpd:{category:"system",icon:"🕐"},ntpd:{category:"system",icon:"🕐"},log:{category:"system",icon:"📝",daemon:false},syslog:{category:"system",icon:"📝"},rpcd:{category:"system",icon:"⚡"},ubus:{category:"system",icon:"🔗"},boot:{category:"system",icon:"🚀",daemon:false},done:{category:"system",icon:"✅",daemon:false},sysfixtime:{category:"system",icon:"🕐",daemon:false},sysctl:{category:"system",icon:"⚙️",daemon:false},led:{category:"system",icon:"💡",daemon:false},gpio_switch:{category:"system",icon:"🔘",daemon:false},umount:{category:"system",icon:"💾",daemon:false},urandom_seed:{category:"system",icon:"🎲",daemon:false},ucitrack:{category:"system",icon:"📋",daemon:false},bootcount:{category:"system",icon:"🔢",daemon:false},packet_steering:{category:"network",icon:"📡",daemon:false},};this.availableServices=[];this.checkInterval=null;this.pollIntervalMs=10000;this.pollIntervalExecMs=30000;this._onVisibilityChange=null;this._statusCache=new Map();this._serviceElements=new Map();this._rcListAll=null;this._processNameMap={ubus:"ubusd",rpcd:"rpcd",dnsmasq:"dnsmasq",dropbear:"dropbear",uhttpd:"uhttpd",nginx:"nginx",odhcpd:"odhcpd",cron:"crond",sysntpd:"ntpd",};this._rcListOne=null;this._serviceListOne=null;this._deepCheck=this._safeGetItem("proton-services-deep-check")==="true";this._initdCache=null;this._initdCacheAt=0;this._initdCacheTtlMs=5*60*1000;this._initActionCache=new Map();this._mounted=false;this._useExecMode=false;this._mutationObserver=null;this._updateQueue=[];this._isUpdating=false;this._debug=this._safeGetItem("proton-services-widget-debug")==="1"||window.protonServicesWidgetDebug===true;this._uiLogLines=[];this._backendRetryTimer=null;this._backendRetryAttempts=0;this._backendRetryDelaysMs=[250,500,1000,2000,4000];}
_safeGetItem(key){try{return localStorage.getItem(key);}catch(e){return null;}}
_safeSetItem(key,value){try{localStorage.setItem(key,value);return true;}catch(e){return false;}}
escapeHtml(value){return String(value).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");}
_isValidServiceName(value){if(typeof value!=="string")return false;if(value.length<1||value.length>64)return false;return/^[A-Za-z0-9_-]+$/.test(value);}
_normalizeServiceList(list){if(!Array.isArray(list))return[];const out=[];const seen=new Set();for(const name of list){if(!this._isValidServiceName(name))continue;if(seen.has(name))continue;seen.add(name);out.push(name);}
return out;}
_logInfo(message,extra){try{if(typeof console!=="undefined"&&console&&typeof console.info==="function"){if(typeof extra!=="undefined")
console.info("[ProtonServicesWidget]",message,extra);else console.info("[ProtonServicesWidget]",message);}}catch(e){}}
_logDebug(message,extra){if(!this._debug)return;try{if(typeof console!=="undefined"&&console&&typeof console.debug==="function"){if(typeof extra!=="undefined")
console.debug("[ProtonServicesWidget]",message,extra);else console.debug("[ProtonServicesWidget]",message);}}catch(e){}}
_getUiLogEl(){return document.getElementById("proton-services-log");}
_formatTime(d){const pad=(n)=>String(n).padStart(2,"0");return`${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(

        d.getSeconds(),

      )}`;}
_formatElapsedMs(ms){if(typeof ms!=="number"||!isFinite(ms))return"";if(ms<1000)return`${Math.round(ms)}ms`;return`${(ms / 1000).toFixed(1)}s`;}
_appendUiLogLine(text){if(!text)return;const el=this._getUiLogEl();if(!el)return;const time=this._formatTime(new Date());this._uiLogLines.push({time,text:String(text)});if(this._uiLogLines.length>12)
this._uiLogLines.splice(0,this._uiLogLines.length-12);el.innerHTML=this._uiLogLines.map((l)=>`<div class="proton-services-log-line"><span class="proton-services-log-time">${this.escapeHtml(

              l.time,

            )}</span><span class="proton-services-log-text">${this.escapeHtml(

              l.text,

            )}</span></div>`,).join("");}
_clearBackendRetry(){if(this._backendRetryTimer){clearTimeout(this._backendRetryTimer);this._backendRetryTimer=null;}
this._backendRetryAttempts=0;}
_scheduleBackendRetry(reason){if(!this._mounted)return;if(this._backendRetryTimer)return;if(this._backendRetryAttempts>=this._backendRetryDelaysMs.length)
return;const delay=this._backendRetryDelaysMs[this._backendRetryAttempts++]||1000;this._logDebug("Scheduling backend retry",{reason,delay});this._appendUiLogLine(`Waiting for LuCI API... (${this._formatElapsedMs(delay)})`,);this._backendRetryTimer=setTimeout(()=>{this._backendRetryTimer=null;if(!this._mounted)return;if(this._isUpdating)return;this.updateAllStatuses();},delay);}
_t(key){if(window.protonT){return window.protonT(key);}
if(window.L&&L.tr){const translated=L.tr(key);if(translated!==key)return translated;}
return key;}
getCategoryName(category){const names={custom:this._t("My Services"),network:this._t("Network"),security:this._t("Security"),vpn:this._t("VPN"),adblock:this._t("Ad Blocking"),system:this._t("System"),other:this._t("Other"),};return names[category]||category;}
getServiceDescription(serviceName){const descriptions={dnsmasq:this._t("DNS and DHCP server"),firewall:this._t("Firewall"),network:this._t("Network interfaces"),uhttpd:this._t("LuCI web server"),odhcpd:this._t("DHCPv6 server"),dropbear:this._t("SSH access"),sysntpd:this._t("Time sync"),cron:this._t("Task scheduler"),};if(descriptions[serviceName])return descriptions[serviceName];const info=this.knownServices[serviceName];if(info){if(info.category==="vpn")return this._t("VPN service");if(info.category==="adblock")return this._t("Ad blocking");}
return this._t("System service");}
init(){if(this._safeGetItem("proton-services-widget-enabled")==="false"){return;}
if(!this.isOverviewPage())return;if(!this.injectWidget())return;this.refreshAvailableServices().then(()=>this.renderServices()).catch(()=>{});this.startStatusMonitoring();}
isOverviewPage(){if(typeof L!=="undefined"&&L.env&&Array.isArray(L.env.dispatchpath)){const dp=L.env.dispatchpath;if(dp[0]==="admin"&&dp[1]==="status"&&dp[2]==="overview"){return true;}}
return(document.body.dataset.page==="admin-status-overview"||window.location.pathname.includes("/admin/status/overview"));}
loadServices(){const saved=this._safeGetItem("proton-services-widget");if(saved===null||saved===undefined)return["dnsmasq","dropbear"];try{const parsed=JSON.parse(saved);return this._normalizeServiceList(parsed);}catch(e){return["dnsmasq","dropbear"];}}
saveServices(){this._safeSetItem("proton-services-widget",JSON.stringify(this.services),);}
injectWidget(){const maincontent=document.getElementById("maincontent");if(!maincontent)return false;const existing=document.getElementById("proton-services-widget");if(existing){this._mounted=true;return true;}
let insertPoint=maincontent.querySelector("h2")||maincontent.querySelector("h3")||maincontent.querySelector(".cbi-map")||maincontent.firstElementChild;if(!insertPoint)return false;let widgetsContainer=document.getElementById("proton-widgets-container",);if(!widgetsContainer){const widgetsSection=document.createElement("div");widgetsSection.className="proton-widgets-section";const sectionHeader=document.createElement("div");sectionHeader.className="proton-widgets-section-header";const sectionTitle=document.createElement("h2");sectionTitle.className="proton-widgets-section-title";sectionTitle.textContent=this._t("Widgets");const settingsBtn=document.createElement("button");settingsBtn.className="proton-widgets-settings-btn";settingsBtn.title=this._t("Widget Settings");settingsBtn.innerHTML=`

          <svg class="proton-widgets-settings-icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false"

            fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">

            <line x1="4" y1="6" x2="20" y2="6"></line>

            <circle cx="9" cy="6" r="2"></circle>

            <line x1="4" y1="12" x2="20" y2="12"></line>

            <circle cx="15" cy="12" r="2"></circle>

            <line x1="4" y1="18" x2="20" y2="18"></line>

            <circle cx="7" cy="18" r="2"></circle>

          </svg>

        `;settingsBtn.addEventListener("click",()=>this.showAddServiceModal());sectionHeader.appendChild(sectionTitle);sectionHeader.appendChild(settingsBtn);widgetsSection.appendChild(sectionHeader);widgetsContainer=document.createElement("div");widgetsContainer.className="proton-widgets-container";widgetsContainer.id="proton-widgets-container";widgetsSection.appendChild(widgetsContainer);insertPoint.parentNode.insertBefore(widgetsSection,insertPoint);}
const widget=document.createElement("div");widget.className="proton-services-widget";widget.id="proton-services-widget";const showLog=this._safeGetItem("proton-services-log")==="true";widget.innerHTML=`

                <div class="proton-services-header">

                    <h3 class="proton-services-title">${this._t(

                      "Services Monitor",

                    )}</h3>

                    <div class="proton-services-info">?

                        <div class="proton-services-tooltip">

                            <div class="proton-services-tooltip-title">${this._t(

                              "Services Monitor",

                            )}</div>

                            <div class="proton-services-tooltip-text">

                                ${this._t(

                                  "Monitor and manage system services. Click on service card to view details and control actions.",

                                )}

                            </div>

                            <div class="proton-services-tooltip-legend">

                                <div class="proton-services-tooltip-legend-item">

                                    <span class="proton-services-tooltip-legend-dot running"></span>

                                    <span>${this._t("Running")}</span>

                                </div>

                                <div class="proton-services-tooltip-legend-item">

                                    <span class="proton-services-tooltip-legend-dot stopped"></span>

                                    <span>${this._t("Stopped")}</span>

                                </div>

                                <div class="proton-services-tooltip-legend-item">

                                    <span class="proton-services-tooltip-legend-dot disabled"></span>

                                    <span>${this._t("Disabled")}</span>

                                </div>

                                <div class="proton-services-tooltip-legend-item">

                                    <span class="proton-services-tooltip-legend-dot unknown"></span>

                                    <span>${this._t("Unknown")}</span>

                                </div>

                            </div>

                        </div>

                    </div>

                </div>

                <div class="proton-services-grid" id="proton-services-grid"></div>

                <div class="proton-services-log" id="proton-services-log" aria-live="polite" style="${

                  showLog ? "" : "display:none"

                }"></div>

            `;widgetsContainer.appendChild(widget);this._mounted=true;this.renderServices();this._appendUiLogLine("Ready");return true;}
getServiceInfo(serviceName){const known=this.knownServices[serviceName]||{};return{name:serviceName,displayName:this.formatDisplayName(serviceName),description:this.getServiceDescription(serviceName),category:known.category||"other",icon:known.icon||"📦",};}
formatDisplayName(name){return name.replace(/[-_]/g," ").replace(/\b\w/g,(c)=>c.toUpperCase());}
cssEscape(value){if(window.CSS&&typeof window.CSS.escape==="function"){return window.CSS.escape(value);}
return String(value).replace(/["\\]/g,"\\$&");}
renderServices(){const grid=document.getElementById("proton-services-grid");if(!grid)return;this._serviceElements.clear();grid.innerHTML="";if(this.services.length===0){const placeholder=document.createElement("div");placeholder.className="proton-services-empty";placeholder.innerHTML=`<span class="proton-services-empty-hint">${this._t(

          "Click ⚙ to add services",

        )}</span>`;grid.appendChild(placeholder);return;}
this.services.forEach((serviceName)=>{const info=this.getServiceInfo(serviceName);const card=this.createServiceCard({...info,serviceName});grid.appendChild(card);});this.updateAllStatuses();}
createServiceCard(info){const card=document.createElement("div");card.className="proton-service-card";card.dataset.service=info.serviceName;card.dataset.category=info.category;const safeDisplayName=this.escapeHtml(info.displayName);const safeDescription=this.escapeHtml(info.description);const safeIcon=this.escapeHtml(info.icon);card.innerHTML=`

                <div class="proton-service-card-header">

                    <span class="proton-service-icon">${safeIcon}</span>

                    <h4 class="proton-service-name">${safeDisplayName}</h4>

                    <button class="proton-service-remove" title="${this._t(

                      "Remove",

                    )}">×</button>

                </div>

                <div class="proton-service-status">

                    <span class="proton-service-status-dot" data-status="checking"></span>

                    <span class="proton-service-status-text">${this._t(

                      "Checking...",

                    )}</span>

                </div>

                <p class="proton-service-description">${safeDescription}</p>

            `;card.querySelector(".proton-service-remove").addEventListener("click",(e)=>{e.stopPropagation();this.removeService(info.serviceName);});this._serviceElements.set(info.serviceName,{card:card,dot:card.querySelector(".proton-service-status-dot"),text:card.querySelector(".proton-service-status-text"),});const cachedStatus=this._statusCache.get(info.serviceName);if(cachedStatus){this.updateServiceCard(info.serviceName,cachedStatus);}
return card;}
async showAddServiceModal(){this._appendUiLogLine("Opening configuration...");const tempWidgetEnabled=this._safeGetItem("proton-temp-widget-enabled")!=="false";const deepCheckEnabled=this._safeGetItem("proton-services-deep-check")==="true";const modal=document.createElement("div");modal.className="proton-service-modal";modal.innerHTML=`

                <div class="proton-service-modal-content">

                    <div class="proton-service-modal-header">

                        <h3 class="proton-service-modal-title">${this._t(

                          "Widget Settings",

                        )}</h3>

                        <button class="proton-service-modal-close">×</button>

                    </div>

                    

                    <div class="proton-widget-toggles">

                        <label class="proton-widget-toggle">

                            <span class="proton-widget-toggle-info">

                                <span class="proton-widget-toggle-icon">🌡</span>

                                <span class="proton-widget-toggle-name">${this._t(

                                  "Temperature Widget",

                                )}</span>

                            </span>

                            <input type="checkbox" id="proton-temp-widget-toggle" ${

                              tempWidgetEnabled ? "checked" : ""

                            }>

                            <span class="proton-widget-toggle-slider"></span>

                        </label>

                        <label class="proton-widget-toggle">

                            <span class="proton-widget-toggle-info">

                                <span class="proton-widget-toggle-icon">🔬</span>

                                <span class="proton-widget-toggle-name">${this._t(

                                  "Deep Service Check",

                                )}</span>

                                <span class="proton-widget-toggle-desc">${this._t(

                                  "Accurate status for adblock, banip, etc.",

                                )}</span>

                            </span>

                            <input type="checkbox" id="proton-deep-check-toggle" ${

                              deepCheckEnabled ? "checked" : ""

                            }>

                            <span class="proton-widget-toggle-slider"></span>

                        </label>

                    </div>

                    

                    <div class="proton-service-modal-section-title">${this._t(

                      "Services",

                    )}</div>

                    

                    <div class="proton-service-search">

                        <input type="text" id="proton-service-search-input" 

                               placeholder="${this._t(

                                 "Search or add custom service...",

                               )}" autocomplete="off" maxlength="64">

                    </div>

                    <div class="proton-service-list" id="proton-service-list">

                        <div class="proton-service-loading">

                            <div class="proton-service-loading-spinner"></div>

                            <span>${this._t("Loading services...")}</span>

                        </div>

                    </div>

                </div>

            `;document.body.appendChild(modal);const tempToggle=modal.querySelector("#proton-temp-widget-toggle");tempToggle.addEventListener("change",()=>{const enabled=tempToggle.checked;this._safeSetItem("proton-temp-widget-enabled",enabled?"true":"false",);const tempWidget=document.querySelector(".proton-temp-widget");if(tempWidget){tempWidget.style.display=enabled?"":"none";}
updateWidgetsSectionVisibility();});const deepToggle=modal.querySelector("#proton-deep-check-toggle");deepToggle.addEventListener("change",()=>{const enabled=deepToggle.checked;this._safeSetItem("proton-services-deep-check",String(enabled));this._deepCheck=enabled;this._statusCache.clear();this.updateAllStatuses();});let onEscape;const closeModal=()=>{modal.classList.remove("active");setTimeout(()=>modal.remove(),250);if(onEscape){document.removeEventListener("keydown",onEscape);onEscape=null;}};modal.querySelector(".proton-service-modal-close").addEventListener("click",closeModal);modal.addEventListener("click",(e)=>{if(e.target===modal)closeModal();});onEscape=(e)=>{if(e.key==="Escape"){closeModal();}};document.addEventListener("keydown",onEscape);await this.refreshAvailableServices();const list=modal.querySelector("#proton-service-list");const searchInput=modal.querySelector("#proton-service-search-input");const addCustomFromSearch=(name)=>{const normalizedName=name.trim().toLowerCase();if(!this._isValidServiceName(normalizedName))return;if(this.services.includes(normalizedName))return;this.addService(normalizedName);searchInput.value="";this.renderServiceList(list,"",this,addCustomFromSearch);};const initialCount=this.renderServiceList(list,"",this,addCustomFromSearch,);this._appendUiLogLine(`Available targets: ${initialCount}`);let searchTimeout;searchInput.addEventListener("input",(e)=>{clearTimeout(searchTimeout);searchTimeout=setTimeout(()=>{const q=String(e.target.value||"").toLowerCase();const count=this.renderServiceList(list,q,this,addCustomFromSearch,);if(q){this._appendUiLogLine(`Search: "${q}" - ${count}`);}else{this._appendUiLogLine(`Available: ${count}`);}},150);});searchInput.addEventListener("keydown",(e)=>{if(e.key==="Enter"){e.preventDefault();const q=searchInput.value.trim();if(q&&this._isValidServiceName(q)&&!this.services.includes(q.toLowerCase())){addCustomFromSearch(q);}}});setTimeout(()=>{modal.classList.add("active");searchInput.focus();},10);}
renderServiceList(container,filter,widget,addCustomCallback){container.innerHTML="";let matchCount=0;const filterLower=(filter||"").toLowerCase().trim();const grouped=new Map();const availableNames=new Set(this.availableServices.map((s)=>s.name));const customServices=this.services.filter((name)=>!availableNames.has(name),);if(customServices.length>0){customServices.forEach((serviceName)=>{const info=this.getServiceInfo(serviceName);if(filterLower){const searchText=`${serviceName} ${info.displayName} ${info.description}`.toLowerCase();if(!searchText.includes(filterLower))return;}
if(!grouped.has("custom")){grouped.set("custom",[]);}
grouped.get("custom").push({...info,name:serviceName,installed:false,isCustom:true,});matchCount++;});}
this.availableServices.forEach((service)=>{const info=this.getServiceInfo(service.name);const knownInfo=this.knownServices[service.name];if(knownInfo&&knownInfo.daemon===false)return;if(filterLower){const searchText=`${service.name} ${info.displayName} ${info.description}`.toLowerCase();if(!searchText.includes(filterLower))return;}
if(!grouped.has(info.category)){grouped.set(info.category,[]);}
grouped.get(info.category).push({...info,...service,installed:service.fromInitd===true});matchCount++;});const sortedCategories=Array.from(grouped.keys()).sort((a,b)=>{if(a==="custom")return-1;if(b==="custom")return 1;return((this.categories[a]?.priority||99)-
(this.categories[b]?.priority||99));});if(sortedCategories.length===0&&filterLower){const isValid=this._isValidServiceName(filterLower);const alreadyAdded=this.services.includes(filterLower);const emptyDiv=document.createElement("div");emptyDiv.className="proton-service-empty-custom";if(!isValid){emptyDiv.innerHTML=`

            <div class="proton-service-empty-icon">🔍</div>

            <div class="proton-service-empty-text">${this._t(

              "No services found",

            )}</div>

            <div class="proton-service-empty-hint">${this._t(

              "Invalid name. Use only: a-z, 0-9, -, _",

            )}</div>

          `;}else if(alreadyAdded){emptyDiv.innerHTML=`

            <div class="proton-service-empty-icon">✓</div>

            <div class="proton-service-empty-text">"${this.escapeHtml(

              filterLower,

            )}" ${this._t("already added")}</div>

          `;}else{emptyDiv.innerHTML=`

            <div class="proton-service-empty-icon">📦</div>

            <div class="proton-service-empty-text">${this._t(

              "Service not found in system",

            )}</div>

            <button class="proton-service-add-custom-btn" data-name="${this.escapeHtml(

              filterLower,

            )}">

              + ${this._t("Add")} "${this.escapeHtml(filterLower)}" ${this._t(

                "as custom",

              )}

            </button>

            <div class="proton-service-empty-hint">${this._t(

              "Or press Enter",

            )}</div>

          `;const btn=emptyDiv.querySelector(".proton-service-add-custom-btn");if(btn&&addCustomCallback){btn.addEventListener("click",()=>{addCustomCallback(filterLower);});}}
container.appendChild(emptyDiv);return 0;}
if(sortedCategories.length===0){container.innerHTML=`<div class="proton-service-empty">${this._t(

          "No services found",

        )}</div>`;return 0;}
sortedCategories.forEach((category)=>{const services=grouped.get(category);const catInfo=this.categories[category]||{};const header=document.createElement("div");header.className="proton-service-list-category";header.innerHTML=`${catInfo.icon || ""} ${this.getCategoryName(

          category,

        )}`;container.appendChild(header);services.forEach((service)=>{const isAdded=this.services.includes(service.name);const isInstalled=service.installed===true;const isCustom=service.isCustom===true;const safeDisplayName=this.escapeHtml(service.displayName);const safeDescription=this.escapeHtml(service.description);const safeIcon=this.escapeHtml(service.icon);const safeNameAttr=this.escapeHtml(service.name);let btnClass="proton-service-item-add";let btnText="+ "+this._t("Add");if(isCustom){btnClass+=" added";btnText=this._t("Remove");}else if(!isInstalled){btnClass+=" not-installed";btnText=this._t("Not installed");}else if(isAdded){btnClass+=" added";btnText=this._t("Remove");}
const item=document.createElement("div");item.className="proton-service-item"+
(isCustom?" proton-service-item-custom":"");item.innerHTML=`

                        <div class="proton-service-item-info">

                            <span class="proton-service-item-icon">${safeIcon}</span>

                            <div>

                                <h4>${safeDisplayName}${

                                  isCustom

                                    ? ' <span class="proton-custom-badge">' +

                                      this._t("custom") +

                                      "</span>"

                                    : ""

                                }</h4>

                                <p>${safeDescription}</p>

                            </div>

                        </div>

                        <button class="${btnClass}" data-service="${safeNameAttr}">

                            ${btnText}

                        </button>

                    `;const isAddedButMissing=isAdded&&!isInstalled&&!isCustom;if(isCustom||isInstalled||isAddedButMissing){const btn=item.querySelector(".proton-service-item-add");if(isAddedButMissing){btn.classList.remove("not-installed");btn.classList.add("added","not-installed-remove");btn.textContent="✕ "+this._t("Remove");}
btn.addEventListener("click",()=>{if(btn.classList.contains("added")||isAddedButMissing){this.removeService(service.name);if(isCustom){item.remove();}else{btn.classList.remove("added","not-installed-remove");if(!isInstalled){btn.classList.add("not-installed");btn.textContent=this._t("Not installed");}else{btn.textContent="+ "+this._t("Add");}}}else{this.addService(service.name);btn.classList.add("added");btn.textContent=this._t("Remove");}});}
container.appendChild(item);});});return matchCount;}
addService(serviceName){if(!this._isValidServiceName(serviceName))return;if(!this.services.includes(serviceName)){this.services.push(serviceName);this.saveServices();this._statusCache.delete(serviceName);this._initActionCache.delete(serviceName);this._appendUiLogLine(`Added: ${serviceName}`);this.renderServices();}}
removeService(serviceName){const index=this.services.indexOf(serviceName);if(index>-1){this.services.splice(index,1);this.saveServices();this._statusCache.delete(serviceName);this._initActionCache.delete(serviceName);this._appendUiLogLine(`Removed: ${serviceName}`);const cached=this._serviceElements.get(serviceName);if(cached&&cached.card&&cached.card.parentNode){cached.card.remove();this._serviceElements.delete(serviceName);this._cleanupEmptyCategoryHeaders();if(this.services.length===0){this.renderServices();}}else{this.renderServices();}}}
_cleanupEmptyCategoryHeaders(){const grid=document.getElementById("proton-services-grid");if(!grid)return;const headers=grid.querySelectorAll(".proton-services-category-header");headers.forEach((header)=>{let nextEl=header.nextElementSibling;if(!nextEl||nextEl.classList.contains("proton-services-category-header")){header.remove();}});}
discoverServicesFromMenu(){const out=[];const seen=new Set();const anchors=document.querySelectorAll('#mainmenu a[href*="/admin/services/"]',);anchors.forEach((a)=>{const href=a.getAttribute("href")||"";const m=href.match(/\/admin\/services\/(.+)$/);if(!m)return;const slug=decodeURIComponent(m[1]).split(/[?#]/)[0].split("/")[0];if(!this._isValidServiceName(slug))return;if(!slug||slug==="services")return;if(seen.has(slug))return;seen.add(slug);out.push({name:slug,fromMenu:true});});return out;}
async discoverServicesFromUbus(){const now=Date.now();if(this._initdCache&&this._initdCache.length>0&&now-this._initdCacheAt<this._initdCacheTtlMs){this._logDebug("Using cached init.d list",this._initdCache.length);return this._initdCache;}
if(window.L&&L.resolveDefault&&L.rpc){try{if(!this._rcListAll){this._rcListAll=L.rpc.declare({object:"rc",method:"list",params:[],expect:{"":{}},});}
const allServices=await L.resolveDefault(this._rcListAll(),{});if(allServices&&typeof allServices==="object"){const names=Object.keys(allServices);if(names.length>0){this._initdCache=names.filter((name)=>this._isValidServiceName(name)).map((name)=>({name,fromInitd:true}));this._initdCacheAt=now;this._logDebug("Discovered services via rc list",this._initdCache.length,);return this._initdCache;}}}catch(e){this._logDebug("rc list error",e);}}
if(window.L&&L.fs&&L.fs.list){try{const files=await L.fs.list("/etc/init.d");this._logDebug("L.fs.list result",files);if(files&&Array.isArray(files)){this._initdCache=files.filter((f)=>f.type==="file"&&!f.name.startsWith(".")&&this._isValidServiceName(f.name),).map((f)=>({name:f.name,fromInitd:true}));this._initdCacheAt=now;this._logDebug("Discovered init.d services via fs.list",this._initdCache.length,);return this._initdCache;}}catch(e){this._logDebug("L.fs.list error",e);}}else{this._logDebug("L.fs.list not available",{L:!!window.L,fs:!!(window.L&&L.fs),list:!!(window.L&&L.fs&&L.fs.list),});}
this._logDebug("No services discovered, not caching");return[];}
async refreshAvailableServices(){this._appendUiLogLine("Loading available services...");const merged=new Map();const initdServices=await this.discoverServicesFromUbus();const initdSet=new Set(initdServices.map((s)=>s.name));const initdCount=initdSet.size;if(initdCount===0){this._appendUiLogLine("Warning: init.d list empty");}else{this._appendUiLogLine(`Init.d config size: ${initdCount}`);}
Object.keys(this.knownServices).forEach((name)=>{if(this._isValidServiceName(name)){merged.set(name,{name,fromInitd:initdSet.has(name)});}});this.discoverServicesFromMenu().forEach((s)=>{if(!merged.has(s.name)){merged.set(s.name,{...s,fromInitd:initdSet.has(s.name)});}});initdServices.forEach((s)=>{if(!merged.has(s.name))merged.set(s.name,s);});this.availableServices=Array.from(merged.values());this._appendUiLogLine(`Services loaded: ${this.availableServices.length}`,);}
async updateAllStatuses(){if(!this._mounted)return;if(this._isUpdating){this._logDebug("Skip: update already in progress");return;}
this._isUpdating=true;const startedAt=Date.now();let mode="unknown";this._logInfo("Checking services...");this._appendUiLogLine("Checking services...");const hasRpc=!!(window.L&&L.resolveDefault&&L.rpc);const hasExec=!!(window.L&&L.fs&&L.fs.exec);try{if(!hasRpc&&!hasExec){mode="none";for(const serviceName of this.services){if(this._statusCache.get(serviceName)!=="unknown"){this._statusCache.set(serviceName,"unknown");this.updateServiceCard(serviceName,"unknown");}}
this._scheduleBackendRetry("no-backend");return;}
this._clearBackendRetry();if(hasRpc){try{if(!this._rcListAll){this._rcListAll=L.rpc.declare({object:"rc",method:"list",params:[],expect:{"":{}},});}
const allServices=await L.resolveDefault(this._rcListAll(),{});if(allServices&&typeof allServices==="object"&&Object.keys(allServices).length>0){this._useExecMode=false;mode="rpc";const missingServices=[];const needDeepCheck=[];for(const serviceName of this.services){if(!this._isValidServiceName(serviceName))continue;let status="stopped";if(allServices[serviceName]){const svc=allServices[serviceName];if(svc.running===true){status="running";}else if(svc.enabled===true){if(this._deepCheck){needDeepCheck.push(serviceName);}else{const initCheck=await this.checkViaInitScript(serviceName);if(initCheck==="running"){status="running";this._appendUiLogLine(`[Fallback] ${serviceName} is running`,);}else if(initCheck===null){status="unknown";this._appendUiLogLine(`[Fallback] ${serviceName} init.d check unavailable`,);}}}}else{missingServices.push(serviceName);continue;}
if(this._statusCache.get(serviceName)!==status){this._statusCache.set(serviceName,status);this.updateServiceCard(serviceName,status);}}
for(const serviceName of needDeepCheck){try{const status=await this._deepCheckService(serviceName);if(status==="running"){this._appendUiLogLine(`[Deep] ${serviceName} is running`);}
if(this._statusCache.get(serviceName)!==status){this._statusCache.set(serviceName,status);this.updateServiceCard(serviceName,status);}}catch(e){if(this._statusCache.get(serviceName)!=="stopped"){this._statusCache.set(serviceName,"stopped");this.updateServiceCard(serviceName,"stopped");}}}
if(missingServices.length>0){this._appendUiLogLine(`Checking ${missingServices.length} missing services...`,);}
for(const serviceName of missingServices){try{const status=await this.checkServiceStatus(serviceName);if(this._statusCache.get(serviceName)!==status){this._statusCache.set(serviceName,status);this.updateServiceCard(serviceName,status);}}catch(e){if(this._statusCache.get(serviceName)!=="unknown"){this._statusCache.set(serviceName,"unknown");this.updateServiceCard(serviceName,"unknown");}}}
return;}}catch(e){}}
this._useExecMode=true;mode=hasExec?"exec":hasRpc?"rpc-empty":"none";await this._updateStatusesSequentiallyNoLock();}finally{this._isUpdating=false;const elapsedMs=Date.now()-startedAt;this._logInfo("Check complete",{mode,elapsedMs});let runCount=0;let stopCount=0;let missingCount=0;let errCount=0;for(const st of this._statusCache.values()){if(st==="running")runCount++;else if(st==="stopped")stopCount++;else if(st==="not-installed")missingCount++;else errCount++;}
let statsStr=`${runCount} up, ${stopCount} down`;if(missingCount>0)statsStr+=`, ${missingCount} n/a`;if(errCount>0)statsStr+=`, ${errCount} err`;this._appendUiLogLine(`Check complete [${mode}]: ${statsStr} (${this._formatElapsedMs(elapsedMs)})`,);}}
async _updateStatusesSequentiallyNoLock(){for(const serviceName of this.services){if(!this._mounted)break;if(!this._isValidServiceName(serviceName))continue;this._logDebug("Checking service",serviceName);await this.updateServiceStatus(serviceName);this._logDebug("Checked service",serviceName);await new Promise((r)=>setTimeout(r,100));}}
async updateServiceStatus(serviceName){try{const status=await this.checkServiceStatus(serviceName);if(this._statusCache.get(serviceName)!==status){this._statusCache.set(serviceName,status);this.updateServiceCard(serviceName,status);}}catch(error){if(this._statusCache.get(serviceName)!=="error"){this._statusCache.set(serviceName,"error");this.updateServiceCard(serviceName,"error");}}}
async _deepCheckService(serviceName){if(!window.L||!L.resolveDefault||!L.rpc)return"stopped";try{if(!this._serviceListOne){this._serviceListOne=L.rpc.declare({object:"service",method:"list",params:["name"],expect:{"":{}},});}
const result=await L.resolveDefault(this._serviceListOne(serviceName),null,);if(result&&result[serviceName]){const svc=result[serviceName];if(svc.instances&&typeof svc.instances==="object"){const hasActive=Object.values(svc.instances).some((inst)=>inst&&inst.running===true,);if(hasActive)return"running";}
if(svc.data&&typeof svc.data==="object"){const activeIndicators=["enabled","running","active","started",];for(const key of Object.keys(svc.data)){if(key.endsWith("_status")){const val=svc.data[key];if(typeof val==="string"&&activeIndicators.includes(val.toLowerCase())){return"running";}}}}}}catch(e){this._logDebug("Deep check failed for",serviceName,e);}
const initCheck=await this.checkViaInitScript(serviceName);if(initCheck==="running")return"running";if(initCheck===null)return"unknown";return"stopped";}
async checkServiceStatus(serviceName){try{if(!this._isValidServiceName(serviceName))return"unknown";if(window.L&&L.resolveDefault&&L.rpc){try{if(!this._rcListOne){this._rcListOne=L.rpc.declare({object:"rc",method:"list",params:["name"],expect:{"":{}},});}
const result=await L.resolveDefault(this._rcListOne(serviceName),null,);if(result&&result[serviceName]){const svcData=result[serviceName];if(svcData.running===true){return"running";}
if(svcData.enabled===true){if(this._deepCheck){return await this._deepCheckService(serviceName);}
const initCheck=await this.checkViaInitScript(serviceName);if(initCheck==="running")return"running";if(initCheck===null)return"unknown";}
return"stopped";}}catch(e){}}
const initCheck=await this.checkViaInitScript(serviceName);if(initCheck!==null)return initCheck;const pidofCheck=await this.checkViaPidof(serviceName);if(pidofCheck!==null)return pidofCheck;return"not-installed";}catch(error){return"error";}}
async checkViaPidof(serviceName){if(!window.L||!L.fs||!L.fs.exec)return null;const processName=this._processNameMap[serviceName]||serviceName;try{const result=await L.fs.exec("/bin/pidof",[processName]);if(result&&result.code===0)return"running";if(result&&typeof result.code==="number")return"stopped";}catch(e){}
return null;}
async checkViaInitScript(serviceName){if(window.L&&L.fs&&L.fs.exec){if(!this._isValidServiceName(serviceName))return null;const path="/etc/init.d/"+serviceName;const preferred=this._initActionCache.get(serviceName);const runAction=async(action)=>{try{const result=await L.fs.exec(path,[action]);if(!result||typeof result.code!=="number")return null;if(result.code===0)return"running";if(result.code===126||result.code===127)return null;return"stopped";}catch(e){return null;}};if(preferred==="running"||preferred==="status"){const res=await runAction(preferred);if(res==="running")return"running";this._initActionCache.delete(serviceName);}
let sawStopped=false;for(const action of["running","status"]){const res=await runAction(action);if(res==="running"){this._initActionCache.set(serviceName,action);return"running";}
if(res==="stopped"){sawStopped=true;}}
return sawStopped?"stopped":null;}
return null;}
updateServiceCard(serviceName,status){const cached=this._serviceElements.get(serviceName);if(!cached||!cached.card)return;const{dot,text}=cached;dot.className="proton-service-status-dot "+status;text.className="proton-service-status-text "+status;const statusTexts={running:this._t("Running"),stopped:this._t("Stopped"),"not-installed":this._t("Not installed"),error:this._t("Error"),unknown:this._t("Unknown"),};text.textContent=statusTexts[status]||status;}
startStatusMonitoring(){if(!this._mounted)return;this._setupMutationObserver();if(!this._onVisibilityChange){let lastVisibleTime=Date.now();this._onVisibilityChange=()=>{if(document.hidden){lastVisibleTime=Date.now();return;}
const elapsed=Date.now()-lastVisibleTime;if(elapsed>3000){this.updateAllStatuses();}};document.addEventListener("visibilitychange",this._onVisibilityChange);}}
_scheduleNextUpdate(){if(this.checkInterval){clearTimeout(this.checkInterval);this.checkInterval=null;}
if(!this._mounted)return;const interval=this._useExecMode?this.pollIntervalExecMs:this.pollIntervalMs;this.checkInterval=setTimeout(()=>{if(document.hidden){this._scheduleNextUpdate();return;}
this.updateAllStatuses().finally(()=>{this._scheduleNextUpdate();});},interval);}
_setupMutationObserver(){if(this._mutationObserver)return;const widget=document.getElementById("proton-services-widget");if(!widget||!widget.parentNode)return;this._mutationObserver=new MutationObserver((mutations)=>{for(const mutation of mutations){for(const removed of mutation.removedNodes){if(removed===widget||(removed.contains&&removed.contains(widget))){this.stop();return;}}}});this._mutationObserver.observe(widget.parentNode,{childList:true,subtree:true,});}
stop(){this._mounted=false;this._clearBackendRetry();if(this.checkInterval){clearTimeout(this.checkInterval);this.checkInterval=null;}
if(this._onVisibilityChange){document.removeEventListener("visibilitychange",this._onVisibilityChange,);this._onVisibilityChange=null;}
if(this._mutationObserver){this._mutationObserver.disconnect();this._mutationObserver=null;}
this._statusCache.clear();this._serviceElements.clear();this._initActionCache.clear();this._updateQueue=[];this._isUpdating=false;}}
class ProtonTemperatureWidget{constructor(){this._mounted=false;this._pollInterval=null;this._pollIntervalMs=5000;this._sensors=[];this._sensorElements=new Map();this._onVisibilityChange=null;this._rpcMethods=null;this._mutationObserver=null;this._waitTimeout=null;this._isFirstLoad=true;this._emptyAttempts=0;this._maxEmptyAttempts=3;this._debug=window.protonTempDebug===true;this._thresholds={warm:50,hot:70,critical:85,};}
_log(...args){if(this._debug){console.log("[ProtonTemp]",...args);}}
_t(key){if(window.protonT){return window.protonT(key);}
if(window.L&&L.tr){const translated=L.tr(key);if(translated!==key)return translated;}
return key;}
_getSensorType(name){const lowerName=name.toLowerCase();if(lowerName.includes("cpu")||lowerName.includes("processor"))
return"cpu";if(lowerName.includes("soc"))return"soc";if(lowerName.includes("wifi")||lowerName.includes("wireless")||lowerName.includes("wlan"))
return"wifi";if(lowerName.includes("ddr")||lowerName.includes("ram")||lowerName.includes("memory"))
return"ddr";if(lowerName.includes("board")||lowerName.includes("system"))
return"board";return"default";}
_formatSensorName(name){let formatted=name.replace(/^thermal_zone\d+_/,"").replace(/_temp$/,"").replace(/_input$/,"").replace(/[-_]/g," ").trim();formatted=formatted.replace(/\b\w/g,(c)=>c.toUpperCase());const translations={Cpu:this._t("CPU"),Soc:this._t("SoC"),Wifi:this._t("WiFi"),Ddr:this._t("DDR"),Board:this._t("Board"),};for(const[key,value]of Object.entries(translations)){formatted=formatted.replace(new RegExp(`\\b${key}\\b`,"gi"),value);}
return formatted||this._t("Sensor");}
_getTempLevel(temp){if(temp>=this._thresholds.critical)return"critical";if(temp>=this._thresholds.hot)return"hot";if(temp>=this._thresholds.warm)return"warm";return"normal";}
_getTempStatusText(level){const statusTexts={normal:this._t("Normal"),warm:this._t("Warm"),hot:this._t("Hot"),critical:this._t("Critical"),};return statusTexts[level]||statusTexts.normal;}
_getTempPercent(temp){const maxTemp=100;return Math.min(Math.max((temp/maxTemp)*100,0),100);}
isOverviewPage(){if(typeof L!=="undefined"&&L.env&&Array.isArray(L.env.dispatchpath)){const dp=L.env.dispatchpath;if(dp[0]==="admin"&&dp[1]==="status"&&dp[2]==="overview"){return true;}}
return(document.body.dataset.page==="admin-status-overview"||window.location.pathname.includes("/admin/status/overview"));}
init(){try{if(localStorage.getItem("proton-temp-widget-enabled")==="false"){return;}}catch(e){}
if(!this.isOverviewPage())return;this._waitForServicesWidget();}
_waitForServicesWidget(){const tryInject=()=>{const widgetsContainer=document.getElementById("proton-widgets-container",);const servicesWidget=document.getElementById("proton-services-widget",);if(widgetsContainer){this._injectWidget(widgetsContainer);return true;}else if(servicesWidget){this._injectWidget(servicesWidget);return true;}
return false;};if(tryInject())return;this._mutationObserver=new MutationObserver(()=>{if(tryInject()){this._mutationObserver.disconnect();this._mutationObserver=null;}});const maincontent=document.getElementById("maincontent");if(maincontent){this._mutationObserver.observe(maincontent,{childList:true,subtree:true,});}
this._waitTimeout=setTimeout(()=>{if(this._mutationObserver){this._mutationObserver.disconnect();this._mutationObserver=null;}
if(!document.getElementById("proton-temp-widget")){const maincontent=document.getElementById("maincontent");if(maincontent){let widgetsContainer=document.getElementById("proton-widgets-container",);if(!widgetsContainer){const insertPoint=maincontent.querySelector("h2")||maincontent.querySelector("h3")||maincontent.querySelector(".cbi-map")||maincontent.firstElementChild;if(insertPoint){const widgetsSection=document.createElement("div");widgetsSection.className="proton-widgets-section";const sectionHeader=document.createElement("div");sectionHeader.className="proton-widgets-section-header";const sectionTitle=document.createElement("h2");sectionTitle.className="proton-widgets-section-title";sectionTitle.textContent=this._t("Widgets");sectionHeader.appendChild(sectionTitle);widgetsSection.appendChild(sectionHeader);widgetsContainer=document.createElement("div");widgetsContainer.className="proton-widgets-container";widgetsContainer.id="proton-widgets-container";widgetsSection.appendChild(widgetsContainer);insertPoint.parentNode.insertBefore(widgetsSection,insertPoint,);}}
if(widgetsContainer){this._injectWidget(widgetsContainer);}}}
this._waitTimeout=null;},2000);}
_injectWidget(referenceElement,insertBefore=false){if(!referenceElement){this._log("Cannot inject widget: invalid reference element");return;}
if(document.getElementById("proton-temp-widget")){this._mounted=true;return;}
const widget=document.createElement("div");widget.className="proton-temp-widget";widget.id="proton-temp-widget";widget.innerHTML=`

        <div class="proton-temp-header">

          <h3 class="proton-temp-title">

            ${this._t("Temperature")}

          </h3>

          <div class="proton-temp-info">?

            <div class="proton-temp-tooltip">

              <div class="proton-temp-tooltip-title">${this._t(

                "Temperature Monitor",

              )}</div>

              <div class="proton-temp-tooltip-text">

                ${this._t(

                  "Thermal sensors monitoring. Colors indicate: green - normal, yellow - warm, orange - hot, red - critical.",

                )}

              </div>

              <div class="proton-temp-tooltip-legend">

                <div class="proton-temp-tooltip-legend-item">

                  <span class="proton-temp-tooltip-legend-dot normal"></span>

                  <span>${this._t("Normal")} (&lt; ${

                    this._thresholds.warm

                  }°C)</span>

                </div>

                <div class="proton-temp-tooltip-legend-item">

                  <span class="proton-temp-tooltip-legend-dot warm"></span>

                  <span>${this._t("Warm")} (${this._thresholds.warm}-${

                    this._thresholds.hot - 1

                  }°C)</span>

                </div>

                <div class="proton-temp-tooltip-legend-item">

                  <span class="proton-temp-tooltip-legend-dot hot"></span>

                  <span>${this._t("Hot")} (${this._thresholds.hot}-${

                    this._thresholds.critical - 1

                  }°C)</span>

                </div>

                <div class="proton-temp-tooltip-legend-item">

                  <span class="proton-temp-tooltip-legend-dot critical"></span>

                  <span>${this._t("Critical")} (≥ ${

                    this._thresholds.critical

                  }°C)</span>

                </div>

              </div>

            </div>

          </div>

        </div>

        <div class="proton-temp-grid" id="proton-temp-grid">

          <div class="proton-temp-empty">

            ${this._t("Checking...")}

          </div>

        </div>

      `;if(referenceElement.id==="proton-widgets-container"){referenceElement.appendChild(widget);}else if(referenceElement.parentNode){if(insertBefore){referenceElement.parentNode.insertBefore(widget,referenceElement);}else{referenceElement.parentNode.insertBefore(widget,referenceElement.nextSibling,);}}
this._mounted=true;this._startMonitoring();}
_startMonitoring(){if(this._isFirstLoad){setTimeout(()=>{if(this._mounted){this._updateTemperatures();}},300);}else{this._updateTemperatures();}
this._pollInterval=setInterval(()=>{if(document.hidden)return;this._updateTemperatures();},this._pollIntervalMs);this._onVisibilityChange=()=>{if(!document.hidden&&this._mounted){this._updateTemperatures();}};document.addEventListener("visibilitychange",this._onVisibilityChange);}
async _updateTemperatures(){if(!this._mounted)return;try{const sensors=await this._fetchSensorData();this._log("Fetched sensors:",sensors);if(!sensors||sensors.length===0){this._log("No sensors found, attempt:",this._emptyAttempts+1);this._emptyAttempts++;if(this._isFirstLoad||this._emptyAttempts<this._maxEmptyAttempts){this._renderLoading();if(!this._isFirstLoad){this._sensors=[];}
return;}
this._log("No sensors found after",this._emptyAttempts,"attempts");this._renderEmpty();this._sensors=[];this._isFirstLoad=false;return;}
this._emptyAttempts=0;this._isFirstLoad=false;this._sensors=sensors;this._renderSensors();}catch(e){console.debug("[ProtonTemperatureWidget] Error fetching temps:",e);this._emptyAttempts++;if(this._isFirstLoad||this._emptyAttempts<this._maxEmptyAttempts){this._renderLoading();return;}
if(this._sensors.length===0){this._renderEmpty();}}}
_getRpcMethods(){if(!this._rpcMethods&&window.L&&L.rpc){this._log("Initializing RPC methods");this._rpcMethods={getSensors:L.rpc.declare({object:"luci.proton-temp",method:"getSensors",expect:{sensors:[]},}),list:L.rpc.declare({object:"file",method:"list",params:["path"],}),};}
return this._rpcMethods;}
_normalizeEntries(result){if(Array.isArray(result)){return result;}
if(result&&Array.isArray(result.entries)){return result.entries;}
return[];}
_normalizeData(result){if(typeof result==="string"){return result;}
if(result&&typeof result.data==="string"){return result.data;}
return"";}
async _fetchSensorData(){const sensors=[];this._log("Starting sensor scan...");const rpc=this._getRpcMethods();if(!rpc){console.debug("[ProtonTemperatureWidget] RPC not available");return sensors;}
try{const result=await L.resolveDefault(rpc.getSensors(),[]);this._log("RPC getSensors result:",result);if(result&&Array.isArray(result)){for(const sensor of result){if(sensor.temp!==undefined&&!isNaN(sensor.temp)){const tempC=Math.round(sensor.temp/1000);const peakC=sensor.peak!==undefined?Math.round(sensor.peak/1000):tempC;sensors.push({name:sensor.name||"Sensor",temp:tempC,peak:peakC,path:sensor.path||"",});}}}
if(sensors.length===0){this._log("No sensors from proton-temp RPC, trying alternative...");const thermalResult=await L.resolveDefault(rpc.list("/sys/class/thermal"),[],);const thermalEntries=this._normalizeEntries(thermalResult);this._log("thermal entries (alt):",thermalEntries);if(thermalEntries.some((e)=>e.name&&e.name.startsWith("thermal_zone"),)){this._log("Thermal zones exist but RPC module not available. Please reinstall theme.",);}}}catch(e){console.debug("[ProtonTemperatureWidget] RPC error:",e);}
this._log("Final sensors:",sensors);return sensors;}
_renderSensors(){const grid=document.getElementById("proton-temp-grid");if(!grid)return;const needsRecreate=grid.querySelector(".proton-temp-empty")||grid.children.length!==this._sensors.length||Array.from(grid.children).some((child,index)=>{const sensor=this._sensors[index];if(!sensor)return true;const cardSensor=child.dataset.sensor;return cardSensor!==(sensor.path||sensor.name);});if(needsRecreate){grid.innerHTML="";this._sensorElements.clear();for(const sensor of this._sensors){const card=this._createSensorCard(sensor);grid.appendChild(card);}}else{for(const sensor of this._sensors){this._updateSensorCard(sensor);}}}
_createSensorCard(sensor){const card=document.createElement("div");card.className="proton-temp-card";card.dataset.sensor=sensor.path||sensor.name;const level=this._getTempLevel(sensor.temp);card.dataset.level=level;const peak=sensor.peak||sensor.temp;const formattedName=this._formatSensorName(sensor.name);const statusText=this._getTempStatusText(level);const percent=this._getTempPercent(sensor.temp);card.innerHTML=`

        <div class="proton-temp-value-container">

          <div class="proton-temp-value-wrapper">

            <span class="proton-temp-value">${sensor.temp}</span>

            <span class="proton-temp-unit">°C</span>

          </div>

          <h4 class="proton-temp-sensor-name" title="${

            sensor.name

          }">${formattedName}</h4>

        </div>

        <div class="proton-temp-bar-container">

          <div class="proton-temp-bar" style="width: ${percent}%"></div>

        </div>

        <div class="proton-temp-status">

          <span class="proton-temp-status-dot"></span>

          <span class="proton-temp-status-text">${statusText}</span>

          <span class="proton-temp-peak">${this._t("Peak")}: ${peak}°C</span>

        </div>

      `;this._sensorElements.set(sensor.path||sensor.name,{card:card,value:card.querySelector(".proton-temp-value"),bar:card.querySelector(".proton-temp-bar"),statusText:card.querySelector(".proton-temp-status-text"),peak:card.querySelector(".proton-temp-peak"),});return card;}
_updateSensorCard(sensor){const elements=this._sensorElements.get(sensor.path||sensor.name);if(!elements)return;const level=this._getTempLevel(sensor.temp);const statusText=this._getTempStatusText(level);const percent=this._getTempPercent(sensor.temp);const peak=sensor.peak||sensor.temp;elements.card.dataset.level=level;elements.value.textContent=sensor.temp;elements.bar.style.width=`${percent}%`;elements.statusText.textContent=statusText;elements.peak.textContent=`${this._t("Peak")}: ${peak}°C`;}
_renderLoading(){const grid=document.getElementById("proton-temp-grid");if(!grid)return;if(grid.querySelector(".proton-temp-loading"))return;grid.innerHTML=`

        <div class="proton-temp-loading">

          ${this._t("Checking...")}

        </div>

      `;}
_renderEmpty(){const grid=document.getElementById("proton-temp-grid");if(!grid)return;grid.innerHTML=`

        <div class="proton-temp-empty">

          ${this._t("No temperature sensors found")}

        </div>

      `;}
stop(){this._mounted=false;if(this._pollInterval){clearInterval(this._pollInterval);this._pollInterval=null;}
if(this._onVisibilityChange){document.removeEventListener("visibilitychange",this._onVisibilityChange,);this._onVisibilityChange=null;}
if(this._mutationObserver){this._mutationObserver.disconnect();this._mutationObserver=null;}
if(this._waitTimeout){clearTimeout(this._waitTimeout);this._waitTimeout=null;}
this._sensorElements.clear();}}
function initChannelAnalysisEnhancements(){const tryMove=()=>{if(!document.querySelector('[id="channel_graph"]'))return false;const tabMenu=document.querySelector("ul.cbi-tabmenu");if(!tabMenu)return false;const button=document.querySelector(".cbi-title-section .cbi-title-buttons > button.cbi-button.cbi-button-edit",);if(!button)return false;if(tabMenu.contains(button))return true;tabMenu.appendChild(button);tabMenu.classList.add("proton-has-tabmenu-button");button.classList.add("proton-tabmenu-refresh");const label=button.textContent&&button.textContent.trim()?button.textContent.trim():"Обновить данные";button.textContent="↻";if(!button.getAttribute("title"))button.setAttribute("title",label);if(!button.getAttribute("aria-label"))
button.setAttribute("aria-label",label);const titleButtons=document.querySelector(".cbi-title-section .cbi-title-buttons",);if(titleButtons&&titleButtons.children.length===0)
titleButtons.remove();return true;};if(tryMove())return;const root=document.getElementById("view")||document.getElementById("maincontent");if(!root)return;const observer=new MutationObserver(()=>{if(tryMove())observer.disconnect();});observer.observe(root,{childList:true,subtree:true});setTimeout(()=>{tryMove();},250);}
function initWidget(){if(window.protonServicesWidget&&window.protonServicesWidget._mounted){return;}
if(window.protonServicesWidget&&typeof window.protonServicesWidget.stop==="function"){window.protonServicesWidget.stop();}
window.protonServicesWidget=new ProtonServicesWidget();window.protonServicesWidget.init();}
function initTemperatureWidget(){if(window.protonTemperatureWidget&&window.protonTemperatureWidget._mounted){return;}
if(window.protonTemperatureWidget&&typeof window.protonTemperatureWidget.stop==="function"){window.protonTemperatureWidget.stop();}
window.protonTemperatureWidget=new ProtonTemperatureWidget();window.protonTemperatureWidget.init();}
function t(key){if(window.protonT){const translated=window.protonT(key);if(translated!==key)return translated;}
if(window.L&&L.tr){const translated=L.tr(key);if(translated!==key)return translated;}
return key;}
const LOAD_AVERAGE_PATTERN=/^\s*\d+\.\d+[\s,]+\d+\.\d+[\s,]+\d+\.\d+\s*$/;const LOAD_AVERAGE_ROW_INDEX=8;function isOverviewPage(){if(document.body.dataset.page==="admin-status-overview")return true;if(window.location.pathname.includes("/admin/status/overview"))
return true;if(window.location.pathname.match(/\/admin\/?$/))return true;if(window.location.pathname.match(/\/admin\/status\/?$/))return true;try{if(window.L&&L.env&&Array.isArray(L.env.dispatchpath)&&L.env.dispatchpath.join("/")==="admin/status/overview"){return true;}
if(window.L&&L.env&&Array.isArray(L.env.dispatchpath)&&L.env.dispatchpath.join("/")==="admin/status"){return true;}
if(window.L&&L.env&&L.env.nodespec&&L.env.nodespec.action){const action=L.env.nodespec.action;if(action.type==="template"&&action.path==="admin_status/index"){return true;}}}catch(e){}
return false;}
function getOverviewSystemTable(){const byDataPage=document.querySelector('body[data-page="admin-status-overview"] .cbi-section:first-of-type table.table',);if(byDataPage)return byDataPage;if(!isOverviewPage())return null;return document.querySelector("#view .cbi-section:first-of-type table.table, #maincontent #view .cbi-section:first-of-type table.table",);}
function enhanceLoadAverage(){const table=getOverviewSystemTable();if(!table)return;const rows=table.querySelectorAll("tr");if(rows.length<=LOAD_AVERAGE_ROW_INDEX){console.warn("[Proton2025] Load Average: таблица System содержит меньше 9 строк",);return;}
const row=rows[LOAD_AVERAGE_ROW_INDEX];const firstCell=row.querySelector("td:first-child");const secondCell=row.querySelector("td:last-child");if(!firstCell||!secondCell)return;const loadText=secondCell.textContent.trim();if(!LOAD_AVERAGE_PATTERN.test(loadText)){console.warn("[Proton2025] Load Average: строка 9 не содержит паттерн Load Average.","Ожидалось: 'X.XX, X.XX, X.XX', получено:",loadText,"| Label:",firstCell.textContent.trim(),);return;}
if(secondCell.querySelector(".proton-load-average"))return;row.classList.add("proton-load-row");const loadValues=loadText.split(/[,\s]+/).filter((v)=>v);if(loadValues.length<3)return;const loads=loadValues.slice(0,3).map((v)=>parseFloat(v));let cpuCores=1;rows.forEach((r)=>{const fc=r.querySelector("td:first-child");if(fc&&fc.textContent.includes("CPU")){const sc=r.querySelector("td:last-child");if(sc){const coresMatch=sc.textContent.match(/(\d+)\s*x/i);if(coresMatch){cpuCores=parseInt(coresMatch[1]);}}}});function getLoadLevel(load,cores){const normalized=load/cores;if(normalized<0.7)return"low";if(normalized<1.2)return"medium";return"high";}
function getBarWidth(load,cores){return Math.min((load/(cores*2))*100,100);}
const container=document.createElement("div");container.className="proton-load-average";const labels=[t("1 min"),t("5 min"),t("15 min")];loads.forEach((load,index)=>{const level=getLoadLevel(load,cpuCores);const barWidth=getBarWidth(load,cpuCores);const item=document.createElement("div");item.className="proton-load-item";const label=document.createElement("div");label.className="proton-load-label";label.textContent=labels[index];const valueRow=document.createElement("div");valueRow.className="proton-load-value-row";const number=document.createElement("span");number.className="proton-load-number";number.setAttribute("data-level",level);number.textContent=load.toFixed(2);const bar=document.createElement("div");bar.className="proton-load-bar";const fill=document.createElement("div");fill.className="proton-load-bar-fill";fill.setAttribute("data-level",level);fill.style.width=barWidth+"%";bar.appendChild(fill);valueRow.appendChild(number);valueRow.appendChild(bar);item.appendChild(label);item.appendChild(valueRow);container.appendChild(item);});const infoIcon=document.createElement("div");infoIcon.className="proton-load-info";infoIcon.innerHTML="?";const tooltip=document.createElement("div");tooltip.className="proton-load-tooltip";tooltip.innerHTML=`

              <div class="proton-load-tooltip-title">${t(

                "System Load Average",

              )}</div>

              <div class="proton-load-tooltip-text">

                ${t(

                  "Shows the average number of processes waiting for CPU execution. Three values represent the last 1, 5, and 15 minutes.",

                )}

              </div>

              <div class="proton-load-tooltip-legend">

                <div class="proton-load-tooltip-legend-item">

                  <span class="proton-load-tooltip-legend-dot low"></span>

                  <span>${t("Low load")} (&lt; 0.7 × ${t("cores")})</span>

                </div>

                <div class="proton-load-tooltip-legend-item">

                  <span class="proton-load-tooltip-legend-dot medium"></span>

                  <span>${t("Medium load")} (0.7-1.2 × ${t("cores")})</span>

                </div>

                <div class="proton-load-tooltip-legend-item">

                  <span class="proton-load-tooltip-legend-dot high"></span>

                  <span>${t("High load")} (&gt; 1.2 × ${t("cores")})</span>

                </div>

              </div>

            `;infoIcon.appendChild(tooltip);container.appendChild(infoIcon);secondCell.innerHTML="";secondCell.appendChild(container);}
function initLoadAverageEnhancement(){if(isOverviewPage()){let observer=null;let lastEnhanceTime=0;const enhanceThrottle=200;function throttledEnhance(){const now=Date.now();if(now-lastEnhanceTime<enhanceThrottle){return;}
lastEnhanceTime=now;const table=getOverviewSystemTable();if(!table)return;const rows=table.querySelectorAll("tr");if(rows.length<=LOAD_AVERAGE_ROW_INDEX)return;const row=rows[LOAD_AVERAGE_ROW_INDEX];const secondCell=row.querySelector("td:last-child");if(!secondCell)return;if(!secondCell.querySelector(".proton-load-average")){enhanceLoadAverage();}}
function setupObserver(){if(observer){observer.disconnect();}
const maincontent=document.getElementById("maincontent");if(!maincontent)return;observer=new MutationObserver((mutations)=>{let shouldCheck=false;for(const mutation of mutations){if(mutation.type==="childList"||mutation.type==="characterData"){shouldCheck=true;break;}}
if(shouldCheck){throttledEnhance();}});observer.observe(maincontent,{childList:true,subtree:true,characterData:true,});}
const initCheck=setInterval(()=>{const table=getOverviewSystemTable();if(table&&table.querySelectorAll("tr").length>0){enhanceLoadAverage();clearInterval(initCheck);setupObserver();if(typeof L!=="undefined"&&L.poll){L.poll.add(()=>{setTimeout(throttledEnhance,100);},5);}}},100);setTimeout(()=>clearInterval(initCheck),10000);window.addEventListener("hashchange",()=>{setTimeout(()=>{throttledEnhance();},500);});document.addEventListener("visibilitychange",()=>{if(!document.hidden){setTimeout(()=>{throttledEnhance();},300);}});}}
function initAllWidgets(){initWidget();initTemperatureWidget();setTimeout(updateWidgetsSectionVisibility,500);}
if(document.readyState==="loading"){document.addEventListener("DOMContentLoaded",initAllWidgets);}else{if(document.getElementById("maincontent")){initAllWidgets();}else{setTimeout(initAllWidgets,100);}}})();