# Сесията на Klara

Вход, изход, заключване и акаунти. Нищо от Klara не работи като root.

| Част | Роля |
|---|---|
| `greetd` (от дистрибуцията) | проверява паролата с PAM и отваря сесията |
| `klara-greeter` | екранът за вход: Klara + Sora с `KLARA_GREETER=1`, под потребителя на greetd |
| `klara-session` | десктопът на един човек: `ttbusd`, `appd`, `sessiond` и Klara, от вход до изход |
| `sessiond` ([Pod/](../Pod/README.md)) | заключване, захранване, акаунти и въпросите на polkit |
| `accountsservice` (от дистрибуцията) | променя акаунтите, след като polkit разреши |

## Инсталиране

Първо сглобете всичко по [README](../README.md#klara-истински-композитор-linux--wslg). После:

```sh
sudo apt install greetd accountsservice
sudo session/install.sh            # --uninstall маха всичко
```

За вида на Qt програмите сглобете Klara с `qt6-base-dev` (и `qtbase5-dev`). Докато
сесията върви, в `~/.config/gtk-4.0/gtk.css` има ред за libadwaita програмите; ако
вече имате такъв файл, той остава ваш.

Скриптът **не сменя** текущия екран за вход. Оттук има два пътя:

1. **За проба:** GDM, SDDM и другите вече предлагат „Klara“ в списъка със сесии.
2. **Екранът за вход на Klara.** Пазете стария файл, за да има връщане:

   ```sh
   sudo cp /etc/greetd/config.toml /etc/greetd/config.toml.old
   sudo cp /etc/greetd/klara.toml /etc/greetd/config.toml
   sudo systemctl disable gdm3        # или sddm, lightdm: каквото имате
   sudo systemctl enable greetd && sudo reboot
   ```

   Ако екранът не тръгне: `Ctrl+Alt+F3`, вход в конзолата, върнете `.old` и
   стария екран за вход (`systemctl enable gdm3`).

Клавиатурата идва от `/etc/default/keyboard`. За български и английски:
`XKBLAYOUT="us,bg"`, `XKBVARIANT=",phonetic"`, `XKBOPTIONS="grp:alt_shift_toggle"`.

## Клавиши

| Клавиш | Действие |
|---|---|
| `Super+Ctrl+Q` | заключва екрана |
| `Super+Shift+Q` | изход |

## Какво пази и какво не

- Докато е заключено, композиторът не показва и не праща вход на нито една
  програма. Ако `sessiond` падне, екранът остава заключен и услугата се пуска
  пак; ако падне Klara, сесията свършва. Нито едното не отключва.
- Без `sessiond` екранът не се заключва, за да не остане човек отвън.
- След пет грешни пароли `sessiond` чака 30 секунди.
- Програмите на същия потребител са доверени, както във всеки Linux десктоп.
- Няма бърза смяна на потребител, втори фактор (2FA), пръстов отпечатък и
  принудителна смяна на изтекла парола при вход.
