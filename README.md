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
`Ctrl+Shift+D` превключва тъмното стъкло, `Esc` затваря Exposé.
Двете настройки са и в менюто на Control Center в Pane.

## Тестове

```sh
cd packages/klara_dock && flutter test
flutter analyze sora packages
```

## Икони

Иконите в `sora/assets/icons` са подмножество от
[Papirus](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme)
(GPL-3.0, вижте `sora/assets/icons/LICENSE-Papirus`).
