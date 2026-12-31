# SwitchKit

Лёгкий модульный комбайн в верхнем меню macOS для Nintendo Switch (C++20 + Objective-C++/Cocoa + `DiskArbitration`), без Python и сторонних GUI-фреймворков.

## Архитектура и модули
- **Модуль 1 (`SD и Моды`, реализован в `v0.1.0`)**:
  - Мгновенное отслеживание подключения/отключения Switch SD через `DiskArbitration` (ноль фоновых таймеров в простое).
  - Очистка macOS-мусора (`._*`, `.DS_Store`, `.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.TemporaryItems`) и безопасное извлечение (`diskutil eject`).
  - Сканирование `atmosphere/contents` и `atmosphere/contents_disabled` с расшифровкой Title ID через встроенный кэш + обновление `TitleDB` (`US.en.json`) и чтением `toolbox.json` для sysmodules.
  - Включение/выключение игровых модов (`contents` ↔ `contents_disabled`) и sysmodules (`flags/boot2.flag` ↔ `boot2.flag.disabled`).
  - Установка модов и русификаторов перетаскиванием папок или архивов (`.zip`, `.7z`, `.rar`, `.tar*`) без создания `._*`.
- **Модуль 2 (`Сейвы (JKSV)`, ветка `feat/save-vault`)** — планируемый: автобэкап `JKSV/` с историей версий и кросс-конвертациями.
- **Модуль 3 (`Альбом`, ветка `feat/album-sync`)** — планируемый: выгрузка `Nintendo/Album` с сортировкой по названиям игр.
- **Модуль 4 (`Разгон (OC)`, ветка `feat/oc-editor`)** — планируемый: редактор профилей `sys-clk` / 60 FPS / 21:9.
- **Модуль 5 (`Звук`, ветка `feat/audio-bridge`)** — планируемый: низколатентный аудио-мост Switch → Mac.

## Сборка, тесты и установка

```bash
make test
make app
make install
```

Новые модули добавляются отдельными ветками от `main`.
