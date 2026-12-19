# Klara — архитектура (Етап 1)

## Идея

Klara е Wayland композитор (wlroots, C), който вгражда Flutter engine през
Embedder API. Цялата обвивка (Sora) е **едно Flutter дърво** на целия екран.
Неподвижният клиент се вижда през „дупка“ в кадъра на Sora; във всички
останали случаи Sora рисува съдържанието му сама. Затова Dock и Pane не са отделни layer-shell клиенти, а обикновени
widget-и над слоя с прозорци.

```
┌──────────────────────── Sora (Flutter) ────────────────────────┐
│  Wallpaper → Desktop icons → Windows (Spaces, Exposé)          │
│           → Quick Look → Spaces bar → Pane → Dock              │
│                    ▲                                           │
│          ShellController (klara_core)                          │
└────────────────────┼───────────────────────────────────────────┘
                     │ на Windows/Linux: SimulatedShell (в процеса)
                     │ в Klara: WaylandShell (platform channel klara/shell)
┌────────────────────┴───────────────────────────────────────────┐
│  Klara (klara/, C + wlroots 0.17): xdg-shell, вход, Flutter     │
└────────────────────────────────────────────────────────────────┘
```

## Пакети

| Пакет | Роля |
|---|---|
| `packages/klara_core` | Модели (`AppEntry`, `ShellWindow`, менюта), договорът `ShellController`, `SimulatedShell` за разработка; файлове: `FileEntry`, `FileProvider` (`LocalFileProvider`, `MemoryFileProvider` за тестове) |
| `packages/klara_ui` | Liquid Glass: `GlassSurface`, `GlassSettings` (Reduce Transparency, прозрачност, тъмно стъкло), `GlassMenuPanel`/`showGlassMenu`, `AppIcon` (freedesktop имена → SVG), `KlaraLogo`, токени |
| `packages/klara_dock` | Dock: `DockLayout` (чиста математика, с тестове), `Dock`, `DockBounce` |
| `packages/klara_pane` | Pane: менюта и мястото на аплетите вдясно |
| `packages/klara_applets` | Аплетите: договор `Applet`, обща основа `AppletBase`, `AppletHost`, услугите под тях и страниците им в System Settings |
| `packages/klara_finder` | Finder в процеса на обвивката: `FinderService`, прозорци (Icons / List / Columns / Gallery), живият десктоп, Quick Look |
| `packages/klara_wayland` | `WaylandShell` (бекенд върху композитора), `ClientSurface` (мястото на клиент), `ClientPictures` (как изглеждат клиентите), `ClientLayout` (къде са и кой ги рисува) |
| `sora/` | Приложението: тапет, слой с прозорци (Spaces, Exposé), лента със Spaces, сглобяване, глобални клавиши |
| `klara/` | Композиторът: wlroots + Flutter Embedder API (C, meson); `klara/styles/` е видът на Qt програмите |
| `style/` | Видът на GTK програмите и скриптът, който включва двата стила за сесията |

## Dock — поведение

- **Увеличение:** косинусова „гърбица“ около курсора, изчислена върху
  неувеличения layout. Редът се отмества така, че точката под курсора остава
  неподвижна (вижте `dock_layout_test.dart`).
- **Секции:** закачени │ работещи незакачени │ папки (Downloads),
  минимизирани прозорци, Trash.
- **Точка** под работещите приложения.
- **Етикет** с името над посочената икона.
- **Клик:** ако не работи → стартира (bounce до готовност); ако е на заден план
  → фокус; ако вече е на фокус → възстановява минимизиран прозорец, иначе
  Exposé.
- **Десен клик:** glass контекстно меню (прозорци, Keep in Dock, Show in
  Finder, Quit/Open).
- **Влачене:** пренареждане на закачените на живо. Ако издърпаш иконата нагоре
  над Dock, се показва „Remove“ и при пускане приложението се откача (Finder
  не може да се откачи).
- **Автоматично смаляване** на иконите, когато Dock не се събира на екрана.

## Pane — поведение

- Лого Klara (системно меню), името на приложението на фокус с удебелен шрифт,
  после менютата на това приложение. Менютата се сменят с фокуса.
- Менюто се отваря при натискане на бутона (не при пускане). Докато е отворено,
  посочването на друго заглавие го превключва. Повторен клик, клик извън менюто
  или Esc го затварят.
- Клавиатура: ↑/↓ местят избора, Enter избира, ←/→ минават към съседното меню.
- Вдясно са аплетите (виж по-долу). Натискане отваря панела на аплета, колелцето
  отива при него (сила на звука, яркост, език), десен клик предлага да се
  скрие, а влачене със Super го мести или го маха от панела.
- Адаптивност: прозрачен панел и цвят на текста според яркостта на тапета.
  При Reduce Transparency панелът става плътен.

## Аплети

Три нива, в `packages/klara_applets`:

1. **`Applet`** е интерфейсът. Pane, Control Centre и System Settings знаят
   само него: икона, панел, плочка, „има ли го хардуерът“, „активен ли е“.
2. **`AppletBase`** е общото поведение: настройки (`pref`/`setPref`), следене на
   услуга, `run()` (грешката се показва с думи в панела), рамка с заглавие,
   ключ и път към настройките, отваряне и затваряне.
3. **Аплетът** добавя само своето. Най-малкият има `id`, `name`, `buildIcon` и
   `buildContent`.

`AppletHost` държи реда, видимостта (Always / When Active / Don't Show) и
настройките в `~/.config/klara/applets.json`. `KlaraApplets` сглобява
стандартните. Нов аплет се добавя в списъка там и веднага е в Pane и в
System Settings → Menu Bar.

| Аплет | Откъде идват данните |
|---|---|
| Wi-Fi | NetworkManager (D-Bus) |
| Bluetooth | BlueZ (D-Bus), с агент за сдвояване |
| Display | `/sys/class/backlight`, запис през logind |
| Sound | родният протокол на PulseAudio, който PipeWire също говори |
| Battery | UPower, без него `/sys/class/power_supply`; режимите са от power-profiles-daemon |
| Input Sources | композиторът (xkb) |
| Date & Time | часовникът и `timedate1`; имената на дни и месеци са от `intl` |
| Appearance, Control Centre | самата Sora |

Аплетите говорят направо със системните услуги, не през `ttbusd`. Аплет без
услуга или хардуер не се показва в Pane, а System Settings казва защо го няма.
`BusMirror` държи живо копие на обектите на една D-Bus услуга и се оправя, ако
тя спре и тръгне отново. `lib/fakes.dart` има фалшиви NetworkManager и BlueZ за
тестове.

**Клавиатура.** `KeyboardService` пази до 4 подредби (толкова носи
протоколът), клавиша за смяна, Caps Lock, повторението и по желание отделен
език за всеки прозорец (`~/.config/klara/keyboard.json`). Без файл започва с
`/etc/default/keyboard`. Смяната става в xkb, затова важи и за клиентите.
При кирилица бързите клавиши остават по латинската буква на клавиша.
Екраните за вход и заключване показват езика.

**Граници.** Няма известия, затова няма и аплет „Не безпокойте“. Няма мрежи с
фирмен вход (802.1X), VPN и яркост на външни монитори. Текстовете на Klara са
само на английски.

## Прозорци — поведение и анимации

`WindowLayer` (`sora/lib/src/window_layer.dart`) не получава отделни
„събития за анимация“. Той сравнява предишния и текущия `ShellWindow` и
анимира прехода:

| Промяна | Анимация |
|---|---|
| нов прозорец | spring: мащаб 0.94→1 + fade |
| прозорецът изчезва | кратко свиване и fade на „призрак“ |
| `minimized` false→true | снимка (`RepaintBoundary.toImage`) → **Genie** към плочката в Dock |
| `minimized` true→false | обратен Genie от мястото на миниатюрата |
| `zoomed` / `fullscreen` | spring между стария и новия rect |
| друга промяна на rect (drag, resize) | следва курсора 1:1, без анимация |

- **Genie** (`sora/lib/src/genie.dart`): снимката на прозореца се рисува като
  мрежа (`drawVertices`, 48 реда × 12 колони). Долният край води, а страните се
  стесняват като фуния към плочката.
- **Местоположения в Dock:** Dock публикува позицията на всяка плочка в
  `ShellAnchors` (`app:<id>`, `win:<id>`). Докато прозорецът лети, плочката му
  е скрита (`inFlight`), за да не се вижда два пъти.
- **Zoom** (двоен клик на заглавната лента, ⌥ + зелен бутон или
  Window → Zoom): прозорецът запълва работната площ между Pane и Dock.
- **Fullscreen** (зелен бутон или View → Enter Full Screen): Pane и Dock се
  скриват и се показват при докосване на горния или долния ръб на екрана. Под
  Pane слиза и заглавната лента на клиента.
- **Resize** от ръбовете и ъглите, с минимален размер. Прозорецът не може да
  влезе под Pane.

## Finder

Finder работи в процеса на обвивката, но прозорците му са обикновени
`ShellWindow` с `appId == 'finder'`. Затова Dock, Exposé, Spaces и Genie ги
третират като всеки друг прозорец. `FinderService` пази по един
`FinderWindowState` за всеки прозорец и рисува тялото му през
`WindowLayer.contents`.

- **Изгледи:** Icons (миниатюри за снимки), List (сортиране по колона),
  Columns (папките се отварят вдясно; файл показва преглед), Gallery (голям
  преглед и лента с миниатюри). Превключват се от лентата с инструменти,
  View менюто или ⌘1–4.
- **Навигация:** sidebar (Applications, Desktop, Documents, Downloads, Home,
  Pictures, Music, Videos, Trash), назад/напред, път долу (с клик), Go менюто.
- **Селекция** като в macOS: клик, ⌘-клик, ⇧-клик, стрелки. Изборът става при
  натискане, без чакане за двоен клик.
- **Живият десктоп:** иконите на папката Desktop върху тапета, подредени от
  горния десен ъгъл. Влачене с прилепване към мрежата, рамка за избор,
  двоен клик (папка → Finder, файл → Quick Look), десен клик (Clean Up,
  Show Desktop in Finder). Папките се следят (`watch`) и се обновяват сами.
- **Quick Look** (Space или ⌘Y): стъклен панел с изображение, началото на
  текстов файл или голяма икона; ←/→ минават през файловете, Space/Esc затварят.
- **Запис:** `FileOps` мести, копира, преименува и трие в коша; `FinderService`
  пази история за ⌘Z. Изпразване на коша и „Delete Immediately“ питат и не се връщат.
- Dock: Downloads и Trash отварят Finder на съответното място; „Show in
  Finder“ на приложение отваря Applications.

## Spaces и Exposé

- Всеки `ShellWindow` има `space`. Новите прозорци се отварят в текущия Space.
  При смяна на Space всички прозорци се плъзгат хоризонтално заедно (spring),
  а прозорците от други Spaces се рисуват само докато минават през екрана.
- Активиране на приложение или фокус на прозорец от друг Space превключва
  към него. Минимизиран прозорец се връща в Space-а, който гледаш.
- **Exposé** (на приложение: клик върху иконата му в Dock, докато е на фокус,
  или Ctrl+↓) и **Mission Control** (всички прозорци на Space-а: Ctrl+↑ или F3).
  `exposeLayout` (`sora/lib/src/expose_layout.dart`, с тестове) избира броя
  редове, при който прозорците са най-големи, пази пропорциите и реда им и
  никога не ги уголемява. Прозорците се местят и мащабират като картина
  (`Transform`), без да им се праща нов размер. Останалите избледняват,
  фонът се затъмнява и размазва.
- Посочване: синя рамка и заглавие. Клик: прозорецът идва отпред и Exposé се
  затваря. Клик върху фона или Esc: затваря.
- **Лента със Spaces** в Mission Control: миниатюри на всеки Space (клик
  превключва, × при посочване премахва), бутон „+“. Прозорец, пуснат върху
  миниатюра, се премества в този Space.

### Клавиши (на машина за разработка)

| Клавиш | Действие |
|---|---|
| Ctrl+← / Ctrl+→ | предишен / следващ Space |
| Ctrl+↑, F3 | Mission Control |
| Ctrl+↓ | Exposé на текущото приложение |
| Space, Ctrl+Y | Quick Look |
| Ctrl+1…4 | изглед Icons / List / Columns / Gallery |
| Alt+↑ / Alt+↓ | горна папка / отвори |
| Alt+← / Alt+→, Ctrl+[ / Ctrl+] | назад / напред |
| Ctrl+N, Ctrl+W, Ctrl+A, Enter | нов прозорец, затвори, избери всичко, отвори |

На Klara ⌘ ще бъде Super; тук Ctrl и Alt го заместват, защото Windows
прихваща клавиша Win.

### Какво добавихме в `ShellController`

- `ShellWindow.zoomed`, `fullscreen`, `restoreRect`.
- `resizeWindow`: заявка за нов размер. На Wayland това е
  `xdg_toplevel.configure`, а `windows` се променя едва след `commit` на
  клиента, затова няма разтегнати или черни кадри.
- `toggleZoom`, `toggleFullscreen`, `fullscreenWindow`.
- `setScreen(screen, workArea)`: UI-ят съобщава размера на екрана и
  работната площ.
- Spaces: `spaceCount`, `currentSpace`, `switchSpace`, `addSpace`,
  `removeSpace`, `moveWindowToSpace`, `spaceWindows`.
- Exposé: `exposeActive`, `requestExpose(appId)` (`null` = Mission Control),
  `dismissExpose`.
- Приложения в процеса (Finder): `openWindow`, `setWindowTitle`,
  `focusDesktop`, `registerMenuHandler` — менютата им стигат първо до тях.

Какво следва от това за Wayland бекенда:

1. При затваряне композиторът пази последната картина на прозореца, докато
   Sora я поеме.
2. Миниатюрите в Dock са снимка на целия прозорец при минимизирането.
3. Exposé мащабира картината на клиента; клиентът не получава `configure`.
4. Spaces са изцяло в обвивката: композиторът само спира кадрите
   (`frame` callbacks) на прозорците извън екрана.

## Klara — композиторът

`klara/` е wlroots композитор, който пуска Flutter engine (`libflutter_engine.so`
от Embedder API) със Sora като единствен „клиент“ на целия екран.

**Как се рисува.** Flutter рисува със софтуерния renderer. Всеки кадър се
копира в `wlr_buffer` и стои в сцената **над** клиентите. Там, където трябва
да се вижда клиент, Sora рисува напълно прозрачни пиксели (`ClientSurface`,
`BlendMode.clear`). Композиторът поставя клиента отдолу на същото място.
Заоблените ъгли, Dock над прозорец и прозорците един над друг излизат
наготово, защото Sora рисува всичко над клиента.

**Вход.**

- *Мишка:* клиентът получава натискане, ако пикселът на Sora под курсора е
  с alpha 0 (дупка), ако е над popup или в открита част на клиент, който
  Sora рисува сама (`open` в `layout`). Иначе натискането отива при Sora.
  Докато бутонът е натиснат, всичко отива там, където е започнало. Sora
  винаги получава hover, за да работят ефектите на Dock.
- *Клавиатура:* отива при клиента, който Sora е посочила с `focus`, иначе
  при Sora. Клавишите на обвивката (Ctrl+стрелки, F3, Ctrl+Shift+T/D, звук и яркост) винаги
  отиват при Sora. Ctrl+Alt+Backspace спира Klara. Клавишите стигат до Flutter
  като GTK-съвместими `flutter/keyevent` съобщения.

**Протокол `klara/shell`** (JSON method codec, вижте `klara/src/shell.c`):

| Посока | Методи |
|---|---|
| Klara → Sora | `map {id, appId, title, width, height, pid, parent, ownTitle, minWidth…maxHeight}`, `frame {id, ownTitle}`, `limits`, `unmap`, `title`, `geometry` (клиентът сам смени размера), `activate` (клик в клиент), `requestMaximize/Fullscreen {id, on}`, `requestMinimize`, `requestMove`, `requestResize {id,x,y}`, `keyboardGroup {group}` (клавиш смени езика) |
| Sora → Klara | `hello` → размер на екрана, `layout {serial, windows:[{id,x,y,w,h,open}], draw:[{id,slow,hold}]}` (`windows` отдолу нагоре, клиент извън списъка се скрива; `draw` са клиентите, чиято картина трябва на Sora), `configure {id,width,height}`, `state {id,maximized,fullscreen}`, `focus {id|null}`, `close`, `quit`, `keyboard {layouts,variants,options,rate,delay}` → `{ok,group}`, `keyboardGroup {group}` |

**WaylandShell** наследява `SimulatedShell`: Finder и приложенията без
`AppEntry.exec` работят както преди. Клиентът става `ShellWindow` с
нормалната рамка на Sora (52 px заглавие + 1 px линия) и тяло `ClientSurface`.

- *Размер:* промяна на размера на прозореца (resize, zoom, fullscreen) праща
  `configure`. Размер, който клиентът избере сам, се приема.
- *Затваряне:* червеният бутон праща `close` и прозорецът изчезва при `unmap`.
- *Пускане:* приложение с `exec` се стартира като процес; прозорецът му се
  познава по pid.
- *Непознат клиент:* за клиент с непознат `app_id` се създава ново
  приложение в Dock.

**Съдържанието на клиентите.** Кой показва клиента, решава `ClientLayout`
след всеки кадър:

| Положение | Кой рисува | Обновяване |
|---|---|---|
| Прозорецът стои неподвижно | композиторът, през дупката | всеки кадър на клиента, без копие |
| Над него има ъгъл на друг клиент | дупка; само квадратчетата под ъглите рисува Sora | до 4 пъти в секунда |
| Над него има стъкло (Dock, меню, панел) | Sora, за да има какво да се замъгли | при всяка промяна |
| Отваряне, затваряне, zoom, смяна на Space | Sora | при всяка промяна |
| Exposé и Mission Control | Sora, умалено | до 4 пъти в секунда |
| Dock и лентата със Spaces | `WindowPictures`: малка снимка на целия прозорец | при минимизиране, смяна на Space и Mission Control |

- *Път на картината:* `klara/src/content.c` рисува повърхностите на клиента
  (с подповърхностите, без собствената му сянка) в буфер и праща пикселите
  по двоичния канал `klara/content`. Sora отговаря, когато ги покаже; чак
  тогава тръгва следващата картина, така че бавен кадър не трупа опашка.
  Клиент, който иначе не е на екрана, получава `frame` от тези отговори.
- *Поемане от дупката:* анимацията започва, когато картината е пристигнала
  (`prepareContent`, най-много 250 ms). Дотогава дупката остава, а клиентът не
  получава `frame`, за да не избърза пред картината (`hold`).
- *Затваряне:* композиторът оставя последната картина на мястото на
  прозореца, докато Sora затвори дупката; избледнява също последната картина.
- *Стъкло:* `GlassSurface` се обявява чрез `GlassArea`. Нов вид замъгляване
  трябва да мине през него, иначе под него ще има дупка. `GlassLevel` казва
  на кой прозорец е стъклото.
- *Заключен екран:* не се изпращат картини.
- *Цена:* с 620×498 px и software renderer едно копие е 1–2 ms и стига до
  екрана за около 15 ms. Скъпото е прерисуването на Sora: програма с 60 кадъра
  в секунда под Dock заема почти три ядра. `KLARA_DEBUG=1` пише времената.

**Ограничения на тази стъпка:**

- Картините минават през паметта на процесора. С GL или Vulkan композиторът
  чете пикселите обратно от видеокартата; този път е написан, но не е
  пробван, защото средата за разработка няма достъп до GPU.
- Софтуерен renderer и само един изход.
- Няма layer-shell, X11 (Xwayland) и scale ≠ 1.
- Ръбовете за resize над клиент работят, защото Sora рисува там alpha 1/255.

### Прозорците на GTK и Qt програмите

Прозорецът има **една** заглавна лента:

| Програма | Кой рисува лентата |
|---|---|
| Qt, GTK прозорец без header bar, всяка, която не каже друго | Sora |
| GTK header bar, libadwaita, браузъри, Qt без рамка | самата програма |

- *Как се разбира:* програмата казва с `xdg-decoration` или с протокола на KDE
  (`org_kde_kwin_server_decoration`, него ползва GTK). Ако мълчи, но е
  нарисувала сянка около прозореца, лентата е нейна. `ownTitle` носи отговора.
- *Когато лентата е нейна:* ъглите, сянката и ръбовете за resize пак са на Sora.
  Щом програмата поиска да бъде местена (`requestMove`), Klara дава натиснатия
  бутон на Sora и тя движи прозореца (`ClientDragArea`).
- *Граници на размера:* идват от програмата. При непроменим размер няма ръбове
  и зеленият бутон е сив.
- *Диалози:* появяват се над прозореца си, остават над него и отиват в Dock
  заедно с него.
- *Fullscreen:* клиентът получава целия екран.
- *Менюта:* Klara ги обръща или мести, за да не излизат от екрана. Клик
  встрани ги затваря.

**Видът вътре в прозореца** (`style/klara-style.sh`, пуска се от `klara-session`
и `run-nested.sh`). Важи само за програмите, пуснати в Klara:

| Програми | Как |
|---|---|
| GTK 3, GTK 4 | тема `Klara` (`style/data/themes/Klara`) върху вградената Adwaita, светла и тъмна |
| libadwaita | не приема теми: `style/libadwaita.css` през `~/.config/gtk-4.0/gtk.css`. Файлът се създава само ако няма друг и се маха при изход |
| Qt 5, Qt 6 | плъгин `klara/styles/klarastyle.cpp` върху Fusion. Сглобява се за всеки Qt с файлове за разработка (`qt6-base-dev`, `qtbase5-dev`) |

Темата и местата на бутоните се избират през слой на dconf под настройките на
човека (`style/dconf/`). Двата ключа са заключени: в Klara важат нашите, а
избраното за друг десктоп не се променя. Шрифтът е само предложение. След
промяна в `style/dconf/keys` файлът `klara.db` се прави наново от временна папка
с `keys` и `locks/`: `dconf compile style/dconf/klara.db <папка>`.

Flatpak и Snap програмите не виждат темата и плъгина; рамката на прозореца
работи и при тях. Qt Quick програмите със свой вид също запазват своя.

### Сглобяване и пускане (Ubuntu / WSLg)

```sh
sudo apt install build-essential meson ninja-build pkg-config libwlroots-dev \
  libwayland-dev wayland-protocols libxkbcommon-dev libpixman-1-dev libdrm-dev
sudo apt install qt6-base-dev qtbase5-dev  # по желание: видът на Qt програмите
klara/tools/fetch-engine.sh            # libflutter_engine.so + icudtl.dat за версията на Flutter
meson setup klara/build klara && ninja -C klara/build && meson test -C klara/build
(cd sora && flutter build bundle --debug)
klara/tools/run-nested.sh -s klara/build/klara-demo-client
```

- *Къде се пуска:* `run-nested.sh` пуска Klara като прозорец в текущата
  Wayland/X11 сесия (в WSLg: прозорец на Windows).
- *Променливи за Sora:* `KLARA_COMPOSITOR=1` избира `WaylandShell`;
  `KLARA_DEMO_CLIENT` добавя „Demo“ в Dock; `KLARA_TERMINAL` е
  командата, с която се пускат конзолни програми (по подразбиране `skal`);
  `KLARA_SKAL` сочи помощната програма на Skal, ако не е до `klara`.
- *Debug лог:* `KLARA_DEBUG=1`.

## Pod — AppImage приложенията

Услугата е описана в [Pod/README.md](../Pod/README.md). Накратко как я
ползва обвивката:

- `packages/klara_pod`: `PodService` държи каталога през `ttbusd`, свързва се
  сам и продължава да опитва. Без `appd` обвивката работи, но без AppImage.
- `WaylandShell` добавя всяко приложение като `pod.<package_id>`. Прозорецът се
  разпознава по cgroup на процеса, който Klara праща в `map`, а не по `app_id`.
- Quit затваря прозорците, за да може приложението да попита за запис. Каквото
  остане след три секунди, се спира с `app.stop`.
- Finder: Applications е `~/Applications`. Двоен клик върху `.AppImage` или
  пускане в Applications го инсталира, „Uninstall…“ го маха.
- Launchpad (`sora/lib/src/launchpad.dart`, `F4` или иконата в Dock) показва
  целия каталог и инсталациите в ход. `launchpadIndex` се смята при всяка промяна.
- `shellTakesKeyboard`: Launchpad и диалозите вземат клавиатурата от клиента.

## Skal — терминалът

Прозорците рисува Sora; псевдотерминалът е на малка програма на C.

- `skal/skal.c` държи pty и си говори със Sora с рамки (описани в началото на
  файла). `skal --stdio` е за табовете. `skal [команда]` отваря нов прозорец
  през `$XDG_RUNTIME_DIR/klara-skal-$WAYLAND_DISPLAY.sock`; така тръгват
  програмите с `Terminal=true` от Finder и Pod. Когато Sora изчезне,
  програмата получава SIGHUP.
- `packages/klara_vt` е емулаторът: поправено копие на xterm.dart (MIT).
  Разликите са в неговия README и в `test/repairs_test.dart`.
- `packages/klara_skal`: `SkalService` → `SkalWindow` → `SkalTab` → `SkalPane` →
  `SkalSession`. Изходът се обработва на порции до 6 ms; при над 1 MB чакащи
  данни четенето спира и програмата чака.
- *Клавиши:* `Super` е ⌘ (`⌘T` таб, `⌘D`/`⇧⌘D` раздели, `⌘W` затвори, `⌘F`
  търси, `⌘K` изчисти, `⌘+/−/0` шрифт, `⌘,` настройки). Работят и
  `Ctrl+Shift+C/V/T/N/W/F`. `Ctrl+буква` е по физическия клавиш, когато
  подредбата не е латинска. `Ctrl+←/→/↑/↓`, F3 и F4 остават на обвивката.
- *Мишка:* отива при програмата, ако тя я иска; с `Shift` маркира текст.
  `⌘`/`Ctrl`+клик отваря връзка, средният бутон поставя маркираното.
- *Затваряне:* `ShellController.registerCloseGuard` позволява на приложение в
  обвивката да задържи прозорец. Skal пита, ако още работи програма.
- *Настройки:* `~/.config/klara/skal.json`.
- *Клипборд:* `klara/src/clipboard.c` свързва `Clipboard` на Flutter с Wayland.
  Клипбордът на Windows не е свързан, когато Klara е прозорец в WSLg.

## Сесия, вход и акаунти

Инсталиране и клавиши: [session/README.md](../session/README.md).

- **Вход.** greetd пуска Klara като „greeter“ (`KLARA_GREETER=1`). `GreeterApp`
  чете хората от `/etc/passwd` и говори с greetd през `GreetdClient`. След
  вярна парола Klara излиза и greetd пуска `klara-session`.
- **Заключване.** `SessionController.lock()` първо казва на композитора
  (`lock`), който спира входа и скрива клиентите, после рисува `LoginView`.
  `sessiond` проверява паролата с PAM и пази сън (inhibitor), докато екранът
  не е покрит. Sora решава дали е заключено: загубен `sessiond` не отключва.
- **Бездействие.** Композиторът мери времето (`idle`) и уважава
  `idle-inhibit` на видео плейърите.
- **Изход, рестарт, изключване.** Първо затваря приложенията. Което остане с
  отворен прозорец, спира изхода с въпрос. Отворените програми и папки се
  връщат при следващия вход (`~/.local/state/klara/`).
- **Акаунти.** System Settings → `sessiond` → AccountsService през D-Bus.
  polkit решава, а `sessiond` е неговият агент: въпросът за парола е диалог
  на Sora.
- **Писане.** Klara праща само клавиши. `KeyboardTextInput` ги превръща в текст,
  а повтарянето на задържан клавиш е в `input.c`. Още няма методи за въвеждане
  (compose, CJK).

## Отложено за по-късен етап

Widgets и оркестрацията на AppImage (инсталиране с drag-and-drop, Pod) ще се
направят заедно, след основния десктоп. Това е отклонение от
`specs/Phase-1.md`, където двете са част от MVP.

## Следващи стъпки

1. ~~Истински Control Centre и System Settings.~~ Готово, виж „Аплети“.
2. ~~Запис във Finder и AppImage.~~ Готово.
3. Impeller fragment shader за Liquid Glass върху кеширан тапет (вместо
   `BackdropFilter`).
4. Klara: Impeller/GL renderer с external textures (клиентите без копие през
   паметта), DRM backend за истински екран, layer-shell, Xwayland.
