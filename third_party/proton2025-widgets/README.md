# k4reon Proton2025 widgets overlay

Дополнительный слой виджетов для темы `luci-theme-proton2025`.

Файлы взяты с рабочего роутера, где использовалась кастомная сборка темы:

- `services-widget.js` — монитор сервисов и виджет температуры;
- `k4reon-widget-translations.js` — переводы виджетов;
- `k4reon-widgets.css` — стили виджетов, извлечённые из кастомного `cascade.css`;
- `k4reon-widgets-loader.js` — подключает CSS, переводы и `services-widget.js`.

`install-theme.sh` устанавливает эти файлы в `/www/luci-static/proton2025/`
и добавляет загрузчик в `footer.ut` темы Proton2025 после установки или
обновления темы.

Тема Proton2025 распространяется по Apache-2.0; см. `../proton2025/LICENSE`.
