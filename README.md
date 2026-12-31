# SwitchKit

Лёгкий модульный комбайн в верхнем меню macOS для Nintendo Switch (C++20 + Objective-C++/Cocoa + `DiskArbitration`), без Python и сторонних GUI-фреймворков.

## Архитектура и модули
- **Язык интерфейса**: переключатель **Русский / English** в трее и в окне (с автоопределением при первом запуске).
- **Модуль 1 (`SD и Моды`, реализован в `v0.1.0`–`v0.2.0`)**:
  - Мгновенное отслеживание подключения/отключения Switch SD через `DiskArbitration` (ноль фоновых таймеров в простое).
  - Очистка macOS-мусора (`._*`, `.DS_Store`, `.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.TemporaryItems`) и безопасное извлечение (`diskutil eject`).
  - Сканирование `atmosphere/contents` и `atmosphere/contents_disabled` с расшифровкой Title ID через встроенный кэш + обновление `TitleDB` (`US.en.json`) и чтением `toolbox.json` для sysmodules.
  - Включение/выключение игровых модов (`contents` ↔ `contents_disabled`) и sysmodules (`flags/boot2.flag` ↔ `boot2.flag.disabled`).
  - Установка модов и русификаторов перетаскиванием папок или архивов (`.zip`, `.7z`, `.rar`, `.tar*`) без создания `._*`.
- **Модуль 2 (`Сейвы (JKSV)`, ветка `feat/save-vault`)** — планируемый: автобэкап `JKSV/` с историей версий и кросс-конвертациями.
- **Модуль 3 (`Альбом`, ветка `feat/album-sync`)** — планируемый: выгрузка `Nintendo/Album` с сортировкой по названиям игр.
- **Модуль 4 (`Разгон (OC)`, реализован в `v0.3.0`)**: редактор `sys-clk/config.ini` и `horizon-oc/config.ini` с профилями и проверками безопасности под все ревизии (**Switch v1 Erista**, **Switch v2 Mariko**, **Switch Lite**, **Switch OLED**), сохраняющий `[values]` и `crc32` без искажений.
- **Модуль 5 (`Звук`, ветка `feat/audio-bridge`)** — планируемый: низколатентный аудио-мост Switch → Mac.

## Сборка, тесты и установка

```bash
make test
make app
make install
```

Новые модули добавляются отдельными ветками от `main`.
