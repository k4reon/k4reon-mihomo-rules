/* k4reon Proton2025 widget overlay loader */
(function () {
    if (window.__k4reonWidgetsLoader) return;
    window.__k4reonWidgetsLoader = true;

    var base = '/luci-static/proton2025/';
    var officialT = window.protonT;

    var css = document.createElement('link');
    css.rel = 'stylesheet';
    css.href = base + 'k4reon-widgets.css';
    document.head.appendChild(css);

    var tr = document.createElement('script');
    tr.src = base + 'k4reon-widget-translations.js';
    tr.onload = function () {
        var widgetT = window.protonT;
        window.protonT = function (key) {
            var value = officialT ? officialT(key) : key;
            if (value !== key) return value;
            return widgetT ? widgetT(key) : key;
        };

        var widget = document.createElement('script');
        widget.src = base + 'services-widget.js';
        document.body.appendChild(widget);
    };
    document.body.appendChild(tr);
})();
