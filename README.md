# Klara Desktop Suite

Десктоп система за Linux с Wayland. Обвивката е изцяло на Dart/Flutter.

| Компонент | Какво е |
|---|---|
| **Klara** | системата / композиторът |
| **Sora** | десктоп обвивката (`sora/`) |
| **Dock** | `packages/klara_dock` |
| **Pane** | горният панел с менюта (`packages/klara_pane`) |
| **Skal** | терминал и shell |
| **Pod** | контейнер за приложения |

Архитектура и поведение: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Спецификации: [specs/](specs/).

## Стартиране (Windows/Linux за разработка)

```sh
cd sora
flutter pub get
flutter run -d windows     # или: -d linux
```

Dev клавиши: `Ctrl+Shift+T` включва и изключва Reduce Transparency,
`Ctrl+Shift+D` превключва тъмното стъкло, `Ctrl+←/→` сменя Space,
`Ctrl+↑` (или F3) отваря Mission Control, `Ctrl+↓` Exposé на приложението,
`Space` Quick Look, `Esc` затваря. Всички клавиши на Finder са в
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Finder показва истинските папки на потребителя (Desktop, Home, Downloads…)
само за четене: нищо не се мести, преименува или трие.
Двете настройки са и в менюто на Control Center в Pane.

## Klara: истински композитор (Linux / WSLg)

`klara/` е wlroots композитор с вграден Flutter engine. Sora е целият екран, а
Wayland клиентите се показват в прозорци с рамката на Sora.

```sh
klara/tools/fetch-engine.sh
meson setup klara/build klara && ninja -C klara/build
(cd sora && flutter build bundle --debug)
klara/tools/run-nested.sh -s klara/build/klara-demo-client
```

Зависимостите и подробностите са в
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#klara--композиторът).

## Тестове

```sh
cd packages/klara_dock && flutter test   # също klara_core, klara_finder, klara_wayland, sora
flutter analyze sora packages
meson test -C klara/build              # C тестовете на Klara (в Linux)
```

## Икони

Иконите в `sora/assets/icons` са подмножество от
[Papirus](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme)
(GPL-3.0, вижте `sora/assets/icons/LICENSE-Papirus`).
