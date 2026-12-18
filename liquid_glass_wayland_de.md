# Архитектура и базова концепция: Liquid Glass Wayland DE (Linux)

**Платформа:** Linux (Wayland, DRM/KMS, `libinput`, `epoll`, `cgroup`)  
**UI и обвивка:** Flutter Native (Dart / Impeller / C Embedder API)  
**Системна шина:** Go (`ttbusd` — аналог на ToolTalk)  
**Софтуерен модел:** AppImage-only (`appd`)  
**Визуален език:** Съвременна macOS Liquid Glass естетика (рефракция, адаптивен контраст, пружинна физика)

---

## 1. Базова концепция

Проектът е **реална десктоп среда и екосистема за Linux върху Wayland**, структурирана по слоест модел в духа на **KDE**, но с модерна и минималистична технологична основа:

* **Flutter Native като пълен UI слой:** Всички видими елементи на средата — глобален **Menu Bar**, плаващ **Liquid Glass Dock**, постоянен **Finder** (десктоп и файлов хост), пространствен **Widgets** слой, Spotlight, Control Center, Sheets и прозоречни декорации.
* **Wayland като единствен дисплей и входен слой:** Композитор/хост (`Smithay` или `wlroots`), който управлява DRM/KMS, `libinput`, `vsync` и `xdg-shell` повърхности.
* **Go ToolTalk шина (`ttbusd`):** Централен семантичен брокер върху Unix domain socket за `Notice`, `Request` и `Offer` съобщения с ясни обхвати (`session`, `app`, `window`, `document`) и политики за сигурност (ACL).
* **AppImage-only жизнен цикъл:** Потребителските приложения се инсталират, стартират, проследяват и премахват само като `.AppImage` файлове, без класически системен пакетен мениджър.

---

## 2. Слоеста архитектура

```mermaid
flowchart TB
    subgraph UI["Flutter Native Shell & System Apps (Dart / Impeller)"]
        MB["Menu Bar"]
        DOCK["Liquid Glass Dock"]
        FINDER["Finder (Desktop & File Host)"]
        WIDGETS["Spatial Widgets Layer"]
        OVERLAYS["Spotlight / Control Center / Sheets"]
    end

    subgraph HOST["Wayland Compositor Host (Smithay / wlroots)"]
        DRM["DRM/KMS & vsync"]
        INPUT["libinput (Pointer / Keyboard / Trackpad)"]
        XDG["xdg-shell Server"]
        BUF["DMA-BUF / EGLImage / wl_shm Import"]
    end

    subgraph BUS["Go ToolTalk Bus (ttbusd)"]
        ROUTER["Router: Notice / Request / Offer"]
        SCOPES["Scopes: session | app | window | document"]
        ACL["ACL: UID / cgroup / SHA-256 Digest"]
    end

    subgraph APP["AppImage Daemon (appd)"]
        WATCH["FS Watch: ~/Applications, /opt/ShellApps"]
        META["Desktop & Icon Extractor + Cache"]
        EXEC["Launcher (FUSE + Fallback, cgroup slice)"]
    end

    UI <-->|"External Textures & Pointer/Key Routing"| HOST
    HOST <-->|"Unix Socket (Binary Framing)"| BUS
    APP <-->|"Unix Socket (Binary Framing)"| BUS
    EXEC -->|"WAYLAND_DISPLAY + TTBUS_SOCK"| XDG
```

### Принцип на работа (инвертиран хост — Вариант 1)
* **Flutter Embedder** е визуалният домакин на сесията, а вградената **Wayland сървърна част** приема външните `.AppImage` клиенти (`xdg-shell`) и подава буферите им (`DMA-BUF` / `EGLImage` / `wl_shm`) към Flutter като външни текстури (`FlutterEngineRegisterExternalTexture`).
* **Контролният поток** (прозорци, каталог, команди, събития, теми) минава през `ttbusd`.
* **Графичният и входният поток** (`vsync`, текстури, `pointer`/`keyboard`) минава директно между Wayland хоста и Flutter embedder-а за минимална латентност.

---

## 3. Комуникация между Flutter, Wayland и `ttbusd`

```mermaid
sequenceDiagram
    autonumber
    participant User as Потребител
    participant Flutter as Flutter Embedder (UI)
    participant Host as Wayland Host (xdg-shell)
    participant Bus as Go ttbusd
    participant AppD as AppImage Daemon (appd)
    participant Client as Външен AppImage Клиент

    User->>Flutter: Клик върху икона в Dock
    Flutter->>Bus: Request(app.launch, package_id)
    Bus->>AppD: Маршрутизиран Request(app.launch)
    AppD->>AppD: Проверка FUSE/fallback + cgroup slice
    AppD->>Client: execve (.AppImage) с WAYLAND_DISPLAY & TTBUS_SOCK
    Client->>Host: wl_surface + xdg_toplevel.commit
    Host->>Host: Импорт на DMA-BUF / EGLImage -> texture_id
    Host->>Bus: Notice(window.opened, window_id, texture_id)
    Bus->>Flutter: Notice(window.opened)
    Flutter->>Host: MarkExternalTextureFrameAvailable(texture_id)
    Host-->>User: Рендериран прозорец в Liquid Glass обвивка
```

### Go ToolTalk шина (`ttbusd`)
* **`Notice`:** Еднопосочни събития (`window.opened`, `window.closed`, `window.geometry_committed`, `catalog.app_updated`, `theme.glass`).
* **`Request`:** Команди с `id` за корелация (`app.launch`, `app.install`, `app.uninstall`, `window.focus`, `window.resize`, `window.close`).
* **`Offer`:** Декларативни услуги (напр. Finder регистрира `Offer` за `inode/directory` и `file/*`).
* **Scopes:** `session`, `app`, `window`, `document`.
* **ACL:** Валидация по `uid`, `cgroup` и SHA-256 digest на `.AppImage` файла.

### Основни модели на данни

#### `WindowState`
```json
{
  "window_id": 104,
  "app_id": "org.example.terminal",
  "app_package_id": "foot-terminal",
  "title": "Terminal — bash",
  "texture_id": 12,
  "geometry": { "x": 180, "y": 96, "width": 960, "height": 620 },
  "state": {
    "focused": true,
    "minimized": false,
    "maximized": false,
    "fullscreen": false,
    "z_index": 5
  },
  "capabilities": {
    "resizable": true,
    "closable": true,
    "minimizable": true
  }
}
```

#### `AppCatalogItem`
```json
{
  "package_id": "foot-terminal",
  "file_name": "Foot-1.17.2-x86_64.AppImage",
  "file_path": "/home/user/Applications/Foot-1.17.2-x86_64.AppImage",
  "name": "Foot Terminal",
  "desktop_app_id": "foot",
  "version": "1.17.2",
  "icon_path": "/home/user/.cache/shell/icons/foot-terminal.png",
  "categories": ["System", "TerminalEmulator"],
  "running_windows": [104],
  "is_running": true,
  "installed_at": 1766000000
}
```

---

## 4. AppImage-only жизнен цикъл (`appd`)

```mermaid
stateDiagram-v2
    [*] --> Discovered: Нов .AppImage в ~/Applications или /opt/ShellApps
    Discovered --> Validated: Проверка +x, SHA-256, извличане на .desktop и икона
    Validated --> Cataloged: Notice(catalog.app_registered)
    Cataloged --> Launching: Request(app.launch) -> FUSE/fallback + cgroup slice
    Launching --> Running: Свързан PID/cgroup с xdg_toplevel
    Running --> Cataloged: Всички прозорци затворени (running_windows = [])
    Cataloged --> Uninstalling: Request(app.uninstall)
    Uninstalling --> [*]: Спиране на процеси, чистене на кеш, изтриване
```

* **FUSE устойчивост:** Проверка преди стартиране, с fallback (напр. extract-and-run) или ясна `app.launch_failed` нотификация към Flutter.
* **Точно обвързване:** Всеки стартиран `.AppImage` върви в отделен `cgroup` slice, което позволява на композитора точно да свързва `xdg_toplevel` прозорците с `package_id` (и иконата в Dock-а).

---

## 5. Етап 1 (MVP): macOS поведение и Liquid Glass UI

### Z-ред на сцената
```text
[100] Overlays (Spotlight, Control Center, Sheets, Context Menus)
[ 80] Global Menu Bar (адаптивен прозрачен / Liquid Glass режим)
[ 70] Liquid Glass Dock (пружинен scale, живи миниатюри, Trash)
[ 50] Active & Background Windows (xdg_toplevel като Flutter Texture)
[ 20] Spatial Widgets Layer (small / medium / large, Edit/Jiggle mode)
[  0] Finder Desktop Host & Wallpaper (постоянно активен контекст)
```

### Ключови компоненти на Етап 1
1. **Finder:** Винаги активен контекст (държи левия край на Menu Bar без отворен прозорец), drag-and-drop инсталация на `.AppImage`, изгледи Icons/List/Columns/Gallery, Quick Look (`Space`), `Sidebar` и `Offer` за файлове/директории.
2. **Dock:** Пружинно мащабиране около курсора без преизчисляване на целия layout; разделител между закачени/активни `.AppImage` приложения и минимизирани прозорци (живи миниатюри) + Trash; bounce при стартиране, фокус и App Exposé при повторно натискане.
3. **Анимации и синхронизация:** Spring физика за прозорци, Spaces и Genie-подобно минимизиране към слота в Dock-а; асинхронен `xdg_toplevel.configure` → `commit` цикъл при ресайз, за да няма трептене и черни кадри.
4. **Widgets:** Пасивни повърхности между тапета и прозорците, Edit/Jiggle режим, размери `small/medium/large`, адаптивен контраст и `Notice` абонаменти с TTL кеш.
5. **Liquid Glass:** Custom fragment шейдъри (Impeller) върху кеширан фон за рефракция/отблясъци и концентрични заобляния, плюс задължителен глобален контрол за `opacity` / `Reduce Transparency` (през `theme.glass` в `ttbusd`).

---

## 6. Пътна карта (Linux)

| Етап | Фокус | Критерий за готовност |
| :--- | :--- | :--- |
| **0. Шина и договори** | Go `ttbusd`, ACL по `cgroup`, CLI инспектор, схеми | Pub/Sub, Request/Reply и Offer работят с ниска локална латентност |
| **1. Хост + MVP UI** | Wayland хост + Flutter embedder (първо в nested сесия) + `xdg-shell` → `Texture` + Finder, Dock, Widgets, opacity dial | Старт на `.AppImage` с bounce, плавен ресайз без черни кадри, минимизиране/възстановяване в Dock |
| **2. Системна зрялост** | XDG Portals, PipeWire, мултимонитор, Spaces/Stage, глобални шорткъти | Стабилна ежедневна работа с множество прозорци и дисплеи |
| **3. Авторски концепции** | Правила за автоматизация, мета-изгледи, нови `Offer` модули | Разширения без промяна в ядрото на композитора |

*(Възможен бъдещ порт към BSD се отлага след стабилизиране на Linux ядрото, `ttbusd` и Liquid Glass обвивката.)*