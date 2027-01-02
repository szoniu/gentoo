# Gentoo TUI Installer

Interaktywny installer Gentoo Linux z interfejsem TUI (dialog). Przeprowadza za rękę przez cały proces instalacji — od partycjonowania dysku po działający desktop KDE Plasma / GNOME.

> **Notatki per-urządzenie** (co działa, czego pilnować, co sprawdzić po pierwszym boocie):
> [ThinkPad X1 Nano Gen 1](docs/X1NANO.md) · [GPD Pocket 4](docs/POCKET4.md) ·
> [Framework Laptop 12 / Core Series 3](docs/FRAMEWORK12.md) ·
> [pełne wsparcie sprzętowe](docs/HARDWARE.md). **Jeśli instalujesz na którymś z tych urządzeń —
> przeczytaj jego plik ZANIM zaczniesz**: jest tam rekomendowana konfiguracja i checklista
> po instalacji, której ten README nie powtarza.

## Krok po kroku (od zera do działającego systemu)

> **Instalujesz zdalnie, przez SSH z drugiego komputera?** Kroki 1–4 wykonujesz tak samo
> (przy maszynie docelowej), ale **zanim przejdziesz do kroku 5**, skocz do
> [Zdalna instalacja przez SSH](#zdalna-instalacja-przez-ssh) — trzeba tam uruchomić `sshd`
> i odpalić installer w `tmux`, inaczej zerwane połączenie ubije instalację w połowie.

### 1. Przygotuj bootowalny pendrive

Pobierz Gentoo Live GUI ISO (ma `dialog`, `git`, sterowniki WiFi — wszystko co trzeba):

- https://www.gentoo.org/downloads/ → **amd64** → **LiveGUI USB Image**

Nagraj na pendrive (Linux/macOS):

```bash
# UWAGA: /dev/sdX to twój pendrive, nie dysk systemowy!
sudo dd if=livegui-amd64-*.iso of=/dev/sdX bs=4M status=progress
sync
```

Na Windows użyj [Rufus](https://rufus.ie) lub [balenaEtcher](https://etcher.balena.io).

> **Masz sprzęt z premiery z ostatnich kilkunastu miesięcy?** Sprawdź, ile lat ma kernel
> na ISO — po zabootowaniu `uname -r`. Live ISO starsze niż sam sprzęt potrafi wstać bez
> obrazu poza efifb, bez WiFi i bez touchpada, a wygląda to na awarię instalatora. Wtedy
> pobierz najnowsze ISO albo instaluj przez SSH z ISO innej dystrybucji — installer nie
> wymaga, żeby live ISO było gentoowskie. Konkretny próg dla Framework 12 (Core Series 3):
> kernel **≥ 6.17**, producent podaje 7.1 — patrz [docs/FRAMEWORK12.md](docs/FRAMEWORK12.md).

### 2. Bootuj z pendrive

- Wejdź do BIOS/UEFI (zwykle F2, F12, Del przy starcie)
- **Secure Boot** — możesz wyłączyć lub zostawić włączony (installer obsługuje MOK signing)
- Ustaw boot z USB
- Wybierz opcję **UEFI** (nie Legacy/CSM!)

### 3. Połącz się z internetem

> **Nie licz na modem WWAN/LTE jako źródło sieci na Live ISO** — nawet gdy karta jest w laptopie,
> radio jest zablokowane FCC lockiem, który zwalnia się dopiero na zainstalowanym systemie
> (patrz `docs/HARDWARE.md`). Zostaje WiFi albo kabel — w ultrabookach bez RJ45 (np. X1 Nano)
> oznacza to WiFi lub dongle USB-C→Ethernet.

#### Kabel LAN (ethernet)

Powinno działać od razu. Sprawdź:

```bash
ping -c 3 gentoo.org
```

#### WiFi (bezprzewodowo)

**Opcja A: `iwctl` (iwd)** — dostępny na większości live ISO:

```bash
iwctl
# W interaktywnej konsoli iwctl:
station wlan0 scan
station wlan0 get-networks
station wlan0 connect "NazwaTwojejSieci"
# Wpisz hasło WiFi gdy zapyta
exit
```

**Opcja B: `nmcli` (NetworkManager)** — dostępny na Gentoo LiveGUI:

```bash
nmcli device wifi list
nmcli device wifi connect 'NazwaTwojejSieci' password 'TwojeHaslo'
```

**Opcja C: `wpa_supplicant`** — zawsze dostępny, bardziej manualny:

```bash
# Znajdź interfejs WiFi
ip link show

# Włącz interfejs
ip link set wlan0 up

# Połącz
wpa_supplicant -B -i wlan0 -c <(wpa_passphrase "NazwaTwojejSieci" "TwojeHaslo")
dhcpcd wlan0
```

**Sprawdź połączenie:**

```bash
ping -c 3 gentoo.org
```

### 4. Ustaw datę systemową

Live ISO może mieć przestarzały zegar (np. z 2021 roku). Bez poprawnej daty SSL nie zadziała i `git clone` / `emerge` będą failować.

```bash
# Sprawdź aktualną datę
date

# Jeśli data jest nieprawidłowa, ustaw ręcznie (wstaw aktualną datę):
date -s "2026-02-25 09:00:00"
```

### 5. Sklonuj repo i uruchom installer

```bash
sudo su
git clone https://github.com/szoniu/gentoo.git
cd gentoo
./install.sh
```

> **Błąd SSL przy `git clone`?** Najprawdopodobniej zły zegar systemowy — wróć do kroku 4.
>
> **`Permission denied (publickey)`?** Użyj adresu HTTPS (jak wyżej), nie SSH (`git@github.com:...`). Live ISO nie ma Twoich kluczy SSH.

Installer poprowadzi Cię przez 18 ekranów konfiguracji, a potem zainstaluje wszystko automatycznie.

> **Zdalnie?** Ta komenda musi lecieć wewnątrz `tmux` — patrz
> [Zdalna instalacja przez SSH](#zdalna-instalacja-przez-ssh).

### 6. Po instalacji

Po zakończeniu installer zapyta czy chcesz rebootować. Wyjmij pendrive i uruchom komputer — powinieneś zobaczyć GRUB, a potem ekran logowania SDDM (KDE Plasma) lub GDM (GNOME).

> **Instalowałeś zdalnie?** Reboot ucina sesję SSH — po restarcie łączysz się już
> z zainstalowanym systemem, jako **utworzony w wizardzie user** (nie root: `PermitRootLogin`
> zostaje domyślne). `sshd` jest instalowany i włączany automatycznie (`ENABLE_SSH=yes`).
>
> **Masz czytnik linii papilarnych, modem WWAN albo urządzenie z `docs/`?**
> Instalator kończy się PRZED weryfikacją tych rzeczy — przejdź checklistę post-deploy
> z pliku swojego urządzenia (np. [docs/X1NANO.md](docs/X1NANO.md)). Na OpenRC dochodzi
> jeszcze jednorazowe `sudo fprintd-pam-setup` dla odcisku palca.

Po zalogowaniu — aktualizacja systemu i pakietów:

```bash
sudo emerge --sync                # synchronizacja drzewa Portage
sudo emerge -avuDN @world         # aktualizacja wszystkich pakietów
sudo emerge --depclean             # usunięcie nieużywanych zależności
```

> **UWAGA**: Flagi muszą być wielkie: `-D` (deep), `-N` (newuse). Małe `-d` (debug) i `-n` (noreplace) robią coś zupełnie innego!

## Zdalna instalacja przez SSH

Możesz odpalić instalację zdalnie — uruchom SSH na Live ISO, połącz się z innego komputera i odpal installer przez SSH. To pozwala wygodnie monitorować instalację, kopiować/wklejać, a nawet odejść od maszyny docelowej.

### Konfiguracja SSH na Live ISO

Na maszynie docelowej (bootowanej z Live ISO), otwórz konsolę (TTY lub terminal) i:

```bash
# 1. Ustaw hasło root (Live ISO domyślnie nie ma hasła)
passwd root

# 2. Ustaw datę (Live ISO może mieć przestarzały zegar — SSL nie zadziała)
date -s "2026-02-25 09:00:00"   # wstaw aktualną datę

# 3. Uruchom sshd
#    Gentoo LiveGUI (OpenRC):
rc-service sshd start

#    Jeśli live ISO ma systemd:
systemctl start sshd

# 4. Sprawdź IP
ip -4 addr show | grep inet
```

### Zdalna instalacja z innego komputera

```bash
# Połącz się (wyłączamy klucze SSH, bo Live ISO ich nie ma — łączymy hasłem)
ssh -o PubkeyAuthentication=no root@<IP-live-ISO>

# Sklonuj repo i uruchom installer
git clone https://github.com/szoniu/gentoo.git
cd gentoo
./install.sh
```

Installer działa normalnie przez SSH — dialog TUI renderuje się w terminalu SSH.

> **"Connection refused"?** Sprawdź czy `sshd` działa na Live ISO: `rc-service sshd status`.
>
> **"Encrypted private OpenSSH key detected"?** Twój klient SSH próbuje użyć zaszyfrowanego klucza. Użyj flagi `-o PubkeyAuthentication=no` jak wyżej, żeby wymusić hasło.
>
> **Nie możesz się połączyć mimo poprawnego IP?** Upewnij się, że oba komputery są w **tej samej sieci**. Sieci gościnne (Guest WiFi) są zazwyczaj izolowane od firmowego LAN-u. Podłącz oba urządzenia do tej samej sieci.
>
> **"WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED"?** Po restarcie Live ISO klucze SSH hosta się zmieniają. Usuń stary klucz i połącz się ponownie:
> ```bash
> ssh-keygen -R <IP-live-ISO>
> ssh -o PubkeyAuthentication=no root@<IP-live-ISO>
> ```

### Użyj tmux — ochrona przed zerwaniem sesji SSH

**Ważne:** Instalacja Gentoo trwa długo (kompilacja kernela, KDE). Jeśli połączenie SSH się zerwie, instalacja w zwykłej sesji zostanie przerwana. **Zawsze uruchamiaj installer w tmux:**

```bash
# Na Live ISO (po połączeniu SSH):
tmux new -s install

# Sklonuj repo i uruchom installer wewnątrz tmux
git clone https://github.com/szoniu/gentoo.git
cd gentoo
./install.sh
```

Jeśli połączenie SSH się zerwie:
```bash
# Połącz się ponownie i wróć do sesji
ssh root@<IP-live-ISO>
tmux attach -t install
```

Instalacja będzie nadal działać w tle — nic nie stracisz.

> **tmux nie jest zainstalowany?** Na Gentoo Live ISO zazwyczaj jest. Jeśli nie: `emerge --quiet app-misc/tmux` lub użyj `screen` (`screen -S install`, powrót: `screen -r install`).

### Monitorowanie z drugiego połączenia

Otwórz drugie okno terminala i połącz się ponownie (lub użyj drugiego panelu tmux — `Ctrl+B` potem `"`):

```bash
ssh root@<IP-live-ISO>

# Logi w czasie rzeczywistym
tail -f /tmp/gentoo-installer.log                   # przed chroot
tail -f /mnt/gentoo/tmp/gentoo-installer.log        # w chroot

# Log genkernel (jeśli wybrałeś genkernel)
tail -f /mnt/gentoo/var/log/genkernel.log

# Co się kompiluje
top

# OOM killer
dmesg | grep -i "oom\|killed"
```

## Alternatywne sposoby uruchomienia

```bash
# Tylko konfiguracja (generuje plik .conf, nic nie instaluje)
./install.sh --configure

# Instalacja z gotowego configa (bez wizarda)
./install.sh --config moj-config.conf --install

# Wznów po awarii (skanuje dyski w poszukiwaniu checkpointów)
./install.sh --resume

# Dry-run — przechodzi cały flow BEZ dotykania dysków
./install.sh --dry-run

# Z presetu (np. dla kolegi z NVIDIA + systemd)
./install.sh --config presets/desktop-nvidia-systemd.conf --install
```

## Wymagania

- Komputer z 64-bitowym **UEFI** (nie Legacy BIOS; na 32-bitowym, jak w tabletach z Atomem, instalator odmówi)
- **Secure Boot wyłączony** (lub włączony — installer obsługuje MOK signing)
- Minimum **60 GiB** wolnego miejsca na dysku docelowym
- Połączenie z internetem (LAN lub WiFi)
- Bootowalny pendrive z Gentoo Live ISO (lub dowolne live z `dialog` i `git`)

## Co robi installer

18 ekranów TUI prowadzi przez:

| # | Ekran | Co konfigurujesz |
|---|-------|-------------------|
| 1 | Welcome | Sprawdzenie wymagań (root, UEFI, sieć) |
| 2 | Preset | Opcjonalne załadowanie gotowej konfiguracji |
| 3 | Hardware | Podgląd wykrytego CPU, GPU, dysków, zainstalowanych OS-ów |
| 4 | Init system | systemd (zalecany dla KDE/GNOME) lub OpenRC |
| 5 | Dysk | Wybór dysku + schemat (auto/dual-boot/manual), shrink wizard dla dual-boot |
| 6 | Filesystem | ext4 / btrfs (ze snapshotami) / XFS |
| 7 | Swap | zram (domyślnie) / partycja / plik / brak |
| 8 | Sieć | Hostname + mirror Gentoo |
| 9 | Locale | Timezone, język, keymap |
| 10 | Desktop | KDE Plasma / GNOME / brak (server/minimal) |
| 11 | Kernel | dist-kernel (szybki) lub genkernel (custom); surface-kernel na Surface |
| 12 | Secure Boot | MOK signing — generowanie kluczy, podpisywanie kerneli, shim |
| 13 | GPU | Auto-wykryty sterownik + możliwość zmiany (hybrid GPU / PRIME) |
| 14 | Aplikacje desktopowe | Wybór aplikacji dla KDE/GNOME (Dolphin, Firefox, Kate...) |
| 15 | Użytkownicy | Hasło root, konto użytkownika, grupy |
| 16 | Pakiety | Dodatkowe pakiety + peryferia (fingerprint, thunderbolt, Hyprland, niri...) |
| 17 | Preset save | Opcjonalny eksport konfiguracji na przyszłość |
| 18 | Podsumowanie | Pełny przegląd + potwierdzenie "YES" |

### Wsparcie sprzętowe

- **Microsoft Surface** — auto-detekcja urządzeń Surface (Pro, Book, Laptop, Go...). Dedykowany kernel z patchami `linux-surface`, daemon `iptsd` (touchscreen/rysik), `surface-control` (hardware). Opcje kernela Surface pojawiają się automatycznie w wizardzie.
- **AMD Ryzen / Radeon** — pełne wsparcie Zen 1-5 (znver1/2/3/4/5 w cpu_march_database), `amd-microcode` automatycznie, AMD GPU DRM force-enabled (`DRM_AMDGPU`, `DRM_RADEON`) w hardware-aware kernel patches. Działa z dist-kernel i genkernel.
- **GPD Pocket 4 / x86 tablety** — wsparcie I2C akcelerometrów (Memsic MXC4005/MXC6655, BMA180, KXCJK1013) dla auto-rotacji ekranu. Touchscreen Novatek przez generic `HID_MULTITOUCH`.
- **UMPC portrait panels (GPD Pocket 4, Chuwi MiniBook X)** — auto-detekcja po DMI, automatyczny zapis `fbcon=rotate:1 video=eDP-1:panel_orientation=right_side_up` (Pocket 4) / `video=DSI-1:...` (MiniBook X) do `GRUB_CMDLINE_LINUX_DEFAULT`. Pierwszy boot (GRUB, console, SDDM/Plasma) wyświetla się poprawnie bez ręcznej konfiguracji. Cmdline przeżywa kernel updates (`grub-mkconfig` regeneruje `grub.cfg` z `/etc/default/grub`). Dla Pocket 4 dodatkowo: ALC287 Auto-Mute disable service (głośniki działają od pierwszego boota), POST-INSTALL note w `/root/POST-INSTALL-NOTES.txt` z instrukcją manualnej instalacji `gpd-fan-daemon` (brak ebuilda w main/GURU).
- **Hybrid GPU (NVIDIA Optimus / PRIME)** — auto-detekcja laptopów z dwoma GPU (iGPU + dGPU). Konfiguracja PRIME render offload, `prime-run`, runtime power management.
- **ASUS ROG / TUF** — auto-detekcja płyt ASUS ROG/TUF. Opcjonalna instalacja `asusctl` + `supergfxctl` z overlay zGentoo.
- **Secure Boot (MOK signing)** — generowanie kluczy MOK, podpisywanie kerneli przez `sbsign`, instalacja shim, automatyczny enrollment. Działa z GRUB i dual-boot.
- **Intel Core Ultra / Core Series 3 (Meteor / Lunar / Arrow / Panther / Wildcat Lake)** — `-march` z jawnej tablicy (Wildcat Lake = `pantherlake`), sterownik **`xe` obok `i915`** (Xe2/Xe3 nie są obsługiwane przez i915), `PINCTRL_INTEL_PLATFORM` dla GPIO. Przed `@world` installer weryfikuje w chroocie, że toolchain naprawdę zna wybrane `-march` — nowy CPU + starszy GCC to inaczej błąd kompilacji przy pierwszym pakiecie.
- **Framework Laptop (11/12/13/16)** — auto-detekcja po DMI, moduły `cros_ec` (kontroler EC: bateria, USB-PD, odczyty termiczne). Szczegóły dla modelu 12 z Core Series 3 → [docs/FRAMEWORK12.md](docs/FRAMEWORK12.md).
- **WiFi by vendor** — Intel (BE2xx/AX2xx/AC9xxx, w tym `iwlmld` dla Wi-Fi 7), MediaTek (MT7921E/7925E), Realtek (RTL8852/8821/8822) force-enabled w kernel config żeby localmodconfig nie wyciął sterownika. Wykrywanie idzie **po klasie PCI**, nie po nazwie z `pci.ids` — live ISO ze starą bazą pokazuje nową kartę jako gołe `Device [8086:xxxx]` i po nazwie by jej nie złapało.
- **BitLocker detection** — auto-wykrywa BitLocker-encrypted partycje (Windows 11 24H2 fabrycznie włącza BL na consumer devices), pokazuje warning w hardware detect z instrukcją Windows-side fix.
- **Auto-detekcja peryferiów** — installer wykrywa i oferuje sterowniki/daemony dla: czytnik linii papilarnych (`fprintd`), Thunderbolt (`bolt`), sensory IIO (akcelerometr, żyroskop, ALS), kamera (`v4l-utils`), modem WWAN/LTE (`ModemManager`).
- **Time sync na OpenRC** — `chrony` auto-instalacja i `rc-update add chronyd default` w finalize (bez tego pierwszy `emerge --sync` po reboocie umie pasc na SSL przy zegarze dryfującym).
- **Memory-aware emerge** — per-package MAKEOPTS limits ZAWSZE (nie tylko ≤8 GB RAM): `low-memory.conf` dla webkit/qtwebengine/rust/spidermonkey, `heavy-memory.conf` dla Qt6/KDE (zapobiega OOM cc1plus na 16-thread CPU + Qt6 build).
- **AMD GPU xorg fix** — `xorg-drivers -video_cards_ati` auto-dopisywane w package.use dla amdgpu/radeonsi userów żeby nie ciągać starego DDX z USE conflict.
- **Plasma/GNOME emerge robust** — z `--autounmask-write --autounmask-continue --keep-going` (auto-akceptuje USE changes, kontynuuje przy padach pojedynczych pakietów).
- **`--resume` btrfs subvol** — wykrywa checkpointy + config na btrfs root z subwoluminami (próbuje `subvol=@` przed top-level).
- **Hyprland i niri** — opcjonalne sesje Wayland obok pulpitu, z paskiem, menu programów, terminalem i wybraną klawiaturą. Wybiera się je na ekranie logowania.

## Dual-boot (Windows, Linux, multi-boot)

Installer automatycznie:
- Wykrywa zainstalowane OS-y (Windows, openSUSE, Ubuntu, Fedora, etc.)
- Wykrywa istniejący ESP z Windows Boot Manager i innymi bootloaderami
- Reuse'uje ESP (nigdy go nie formatuje!)
- Oferuje **shrink wizard** — interaktywne zmniejszanie istniejącej partycji (NTFS/ext4/btrfs/xfs) żeby zrobić miejsce na Gentoo
  **Przed zmniejszaniem zrób kopię danych.** Zmniejszanie przenosi pliki, a przerwane w trakcie (brak prądu) może je uszkodzić, przede wszystkim na NTFS. Windowsa bezpieczniej zmniejszyć w nim samym (Zarządzanie dyskami) i dać instalatorowi wolne miejsce; partycji z BitLockerem inaczej się nie da.
- GRUB instaluje się do `EFI/Gentoo/` obok `EFI/Microsoft/` i innych
- `os-prober` dodaje wszystkie wykryte OS-y do menu GRUB
- Partycje z istniejącymi OS-ami są oznaczone w menu — przypadkowe nadpisanie wymaga potwierdzenia `ERASE`
- Po instalacji weryfikuje czy GRUB i wpisy EFI zawierają wszystkie OS-y

Wystarczy wybrać "Dual-boot" w ekranie partycjonowania. Opcja pojawia się automatycznie gdy installer wykryje inny OS na dysku.

**Hibernacja.** Zanim uruchomisz nośnik instalacyjny, wyłącz inne Linuksy normalnie, nie usypiaj ich na dysk: już sam start nośnika Gentoo kasuje sesję zapisaną na dowolnym dysku. Jeśli musisz, dopisz `noresume` do linii jądra w menu startowym nośnika.

Zainstalowane Gentoo nie rusza sesji innego systemu. Własna hibernacja zależy od systemu startowego:

- **systemd:** działa z partycją i z plikiem wymiany, instalator niczego nie musi ustawiać. Nie dopisuj `noresume`, bo ją wyłącza. Wyjątek: jądro inne niż `dist-kernel` (genkernel, jądra Surface), wtedy jak niżej.
- **OpenRC:** działa z partycją wymiany (`resume=PARTUUID=...` w linii jądra). Z plikiem wymiany, zram albo bez wymiany stoi tam `noresume` i pulpit hibernacji nie proponuje.

Kto na OpenRC później doda partycję wymiany i chce na nią hibernować, zmienia `noresume` na `resume=PARTUUID=...` w `GRUB_CMDLINE_LINUX` (`/etc/default/grub`) i uruchamia `grub-mkconfig -o /boot/grub/grub.cfg`. Kto ją usunie, zmienia to samo w drugą stronę: inaczej każdy start czeka na nią ponad 2 minuty. Partycja wymiany dzielona z innym systemem nie jest chroniona. Po aktualizacji jądra najpierw uruchom komputer ponownie: nowe jądro nie wczyta sesji zapisanej przez stare.

Gentoo z OpenRC zainstalowane przed 31.12.2026 kasuje cudze uśpione sesje. Jeśli obok niego usypiasz na dysk innego Linuksa, dopisz do `GRUB_CMDLINE_LINUX` parametr `noresume`, a gdy samo Gentoo usypiasz na własną partycję wymiany, `resume=PARTUUID=...` tej partycji (`blkid` ją pokaże). Potem uruchom `grub-mkconfig -o /boot/grub/grub.cfg`; inne systemy muszą być wtedy wyłączone normalnie, nie uśpione.

## Presety (konfiguracja wielokrotnego użytku)

Gotowe presety w `presets/`:

```
presets/desktop-nvidia-systemd.conf   # NVIDIA + systemd + ext4
presets/desktop-amd-openrc.conf       # AMD + OpenRC + btrfs
presets/desktop-intel-systemd.conf    # Intel + systemd + ext4
```

Presety są **przenośne między maszynami** — wartości sprzętowe (CPU, GPU, dysk) są automatycznie re-wykrywane przy imporcie. Czyli: konfigurujesz raz, instalujesz na wielu komputerach.

Możesz też wyeksportować własny preset w ekranie 17 wizarda. **Hashy haseł w presecie nie ma**, chyba że wybierzesz to przy zapisie (presety zapisane przed 31.12.2026 je mają, więc usuń z nich linie `ROOT_PASSWORD_HASH` i `USER_PASSWORD_HASH`, zanim komuś je dasz); bez nich kreator pyta o hasła po wczytaniu.

## Co jeśli coś pójdzie nie tak

### Recovery menu

Gdy komenda się nie powiedzie, installer wyświetli menu recovery:

- **(r)etry** — ponów komendę (np. po naprawieniu problemu w shellu)
- **(s)hell** — wejdź do shella, napraw ręcznie, wpisz `exit` żeby wrócić
- **(c)ontinue** — pomiń ten krok i kontynuuj (ostrożnie!)
- **(a)bort** — przerwij instalację

### Wznowienie po awarii (`--resume`)

Jeśli instalacja została przerwana (OOM kill, zawieszenie, utrata SSH, przerwa w prądzie), możesz wznowić jedną komendą:

```bash
./install.sh --resume
```

`--resume` automatycznie:
1. Skanuje wszystkie partycje (ext4/btrfs/xfs) w poszukiwaniu danych z poprzedniej instalacji
2. Odzyskuje checkpointy (informacje o ukończonych fazach) i plik konfiguracji
3. Pomija już ukończone fazy i kontynuuje od miejsca przerwania

Co przetrwało na dysku docelowym:
- **Checkpointy** — pliki w `/tmp/gentoo-installer-checkpoints/` na partycji docelowej
- **Config** — `/tmp/gentoo-installer.conf` na partycji docelowej (zapisywany po fazie partycjonowania)

Naraz działa jeden instalator: drugi odmawia z numerem procesu pierwszego i niczego nie zmienia. `--help` i `--dry-run` można uruchomić obok; log próby na sucho to `/tmp/gentoo-installer-dry-run.log`.

`--resume` **nigdy nie partycjonuje ani nie formatuje**: montuje znalezioną instalację albo kończy komunikatem. Nazwy partycji przelicza od miejsca, w którym znalazł dane, więc inna kolejność dysków po restarcie nie szkodzi. Gdy znajdzie kilka przerwanych instalacji, pyta, którą wybrać.

Jeśli config nie przetrwał, instalator odczytuje ustawienia z zainstalowanego systemu, a o resztę pyta w kreatorze. Wybierz tam ten sam dysk; wybór innego to nowa instalacja na nim, a przerwana zostaje nietknięta.

### Drugie TTY — twój najlepszy przyjaciel

Podczas instalacji masz dostęp do wielu konsol. Przełączaj się przez **Ctrl+Alt+F1**...**F6**:

- **TTY1** — installer (tu lecą kompilacje)
- **TTY2-6** — wolne konsole do debugowania

Na drugim TTY możesz:

```bash
# Podgląd co się kompiluje w czasie rzeczywistym
top

# Log installera
tail -f /tmp/gentoo-installer.log                   # przed chroot
tail -f /mnt/gentoo/tmp/gentoo-installer.log        # w chroot

# Log genkernel (jeśli wybrałeś genkernel)
tail -f /mnt/gentoo/var/log/genkernel.log

# Sprawdź czy coś nie zawiesiło się
ps aux | grep -E "tee|emerge|make"
```

### Typowe problemy

#### Przed instalacją

- **`git clone` — SSL certificate not yet valid** — zegar systemowy jest przestarzały. Ustaw datę: `date -s "2026-02-25 09:00:00"` (wstaw aktualną).
- **`git clone` — Permission denied (publickey)** — użyj HTTPS: `git clone https://github.com/szoniu/gentoo.git`, nie SSH (`git@github.com:...`).
- **`nmcli` nie łączy z WiFi** — użyj single quotes zamiast double quotes: `nmcli device wifi connect 'MojaSiec' password 'MojeHaslo'`. Double quotes mogą łamać się na znakach specjalnych w SSID/haśle.
- **Preflight: "Network connectivity required"** — installer pinguje `gentoo.org` i `google.com`. Jeśli sieć działa ale DNS nie, dodaj ręcznie: `echo "nameserver 8.8.8.8" >> /etc/resolv.conf`. Installer próbuje to naprawić automatycznie, ale na świeżym Live ISO DNS może nie być skonfigurowany.

#### W trakcie instalacji

- **`emerge` — "Temporary failure in name resolution"** — DNS przestał działać. Na innym TTY (`Ctrl+Alt+F2`) wpisz: `echo "nameserver 8.8.8.8" >> /etc/resolv.conf`, wróć na TTY1 i wybierz `r` (retry).
- **`chronyd -q` — "No suitable source for synchronisation"** — zegar nie zsynchronizował się z NTP. Nie krytyczne jeśli data jest w miarę poprawna. Wybierz **Continue**.
- **Installer zawisł, nic się nie dzieje** — sprawdź na TTY2 (`Ctrl+Alt+F2`) czy `cc1`/`gcc`/`make` działają w `top`. Jeśli tak — kompilacja trwa, po prostu czekaj. Gentoo kompiluje WSZYSTKO ze źródeł. Kernel: 20-60 min. KDE Plasma / GNOME: 1-4h.
- **Przerwa w prądzie / reboot** — uruchom installer ponownie, zapyta czy wznowić od ostatniego checkpointu. Fazy takie jak kompilacja kernela czy @world nie będą powtarzane.
- **Menu "retry / shell / continue / abort"** — installer napotkał błąd. `r` = spróbuj ponownie, `s` = otwórz shell i napraw ręcznie (potem `exit`), `c` = pomiń ten krok, `a` = przerwij instalację.

#### Ogólne

- **Log** — pełny log instalacji: `/tmp/gentoo-installer.log` (przed chroot) i `/mnt/gentoo/tmp/gentoo-installer.log` (w chroot)
- **Coś jest nie tak z konfiguracją** — użyj `./install.sh --configure` żeby przejść wizarda ponownie

## Interfejs TUI

Installer ma trzy backendy TUI (w kolejności priorytetu):

1. **gum** (domyślny) — nowoczesny, zaszyty w repo jako `data/gum.tar.gz` (~4.5 MB). Ekstraowany automatycznie do `/tmp` na starcie. Zero dodatkowych zależności.
2. **dialog** — klasyczny TUI, dostępny na większości live ISO
3. **whiptail** — fallback gdy brak `dialog`

Backend jest wybierany automatycznie. Żeby wymusić fallback na `dialog`/`whiptail`:

```bash
GUM_BACKEND=0 ./install.sh
```

### Aktualizacja gum

Żeby zaktualizować bundlowaną wersję gum:

```bash
# 1. Pobierz nowy tarball (podmień wersję)
curl -fSL -o data/gum.tar.gz \
  "https://github.com/charmbracelet/gum/releases/download/v0.18.0/gum_0.18.0_Linux_x86_64.tar.gz"

# 2. Zaktualizuj GUM_VERSION w lib/constants.sh (musi pasować do nazwy podkatalogu w tarballi)
#    : "${GUM_VERSION:=0.18.0}"
```

## Hooki (zaawansowane)

Własne skrypty uruchamiane przed/po fazach instalacji:

```bash
cp hooks/before_install.sh.example hooks/before_install.sh
chmod +x hooks/before_install.sh
# Edytuj hook...
```

Dostępne hooki: `before_install` i `after_install` (cała instalacja, przy każdym uruchomieniu, także z `--resume`), a dla każdej fazy `before_<faza>` i `after_<faza>`.
Fazy przed chrootem: `preflight`, `disks`, `stage3_download`, `stage3_verify`, `stage3_extract`, `portage_preconfig`, `chroot`. W chroocie między innymi
`portage_sync`, `world_update`, `users`, `kernel`, `bootloader`, `desktop`, `extras`, `finalize`.

`before_disks` nie rusza przy `--resume`: dysk ma już instalację. Przy `--dry-run` żaden hook nie jest uruchamiany, tylko wymieniony. Błąd hooka nie zatrzymuje instalacji. Dysk przygotowuj w `before_disks`, nie w `before_install`: tylko ten pierwszy czeka, aż padnie zgoda na skasowanie dysku. Hook zna ustawienia instalacji i `MOUNTPOINT` (w chroocie to `/`), hashy haseł nie dostaje.

## Opcje CLI

```
./install.sh [OPCJE] [POLECENIE]

Polecenia:
  (domyślnie)      Pełna instalacja (wizard + install)
  --configure       Tylko wizard konfiguracyjny
  --install         Tylko instalacja (wymaga configa)
  --resume          Wznów po awarii (skanuje dyski)

Opcje:
  --config PLIK     Użyj podanego pliku konfiguracji
  --dry-run         Symulacja bez destrukcyjnych operacji
  --force           Kontynuuj mimo nieudanych prereq
  --non-interactive Przerwij na każdym błędzie (bez recovery menu)
  --help            Pokaż pomoc

Zmienne środowiskowe:
  GUM_BACKEND=0     Wymuś fallback na dialog/whiptail (pomiń gum)
```

## Uruchamianie testów

```bash
bash tests/run_all.sh            # Wszystko po kolei: PASS/FAIL/SKIP per plik, kod 1 przy FAIL
bash tests/run_all.sh --no-shellcheck   # bez lintu (CI ma go jako osobny krok)
```

Pojedynczo:

```bash
bash tests/test_config.sh        # Config round-trip
bash tests/test_hardware.sh      # CPU march (w tym Panther/Wildcat Lake) + GPU database
bash tests/test_disk.sh          # Disk planning dry-run
bash tests/test_makeconf.sh      # make.conf generation
bash tests/test_checkpoint.sh    # Checkpoint validate + migrate
bash tests/test_resume.sh        # Resume from disk scanning + recovery
bash tests/test_multiboot.sh     # Multi-boot OS detection + serialization
bash tests/test_infer_config.sh  # Config inference from installed system
bash tests/test_hybrid_gpu.sh    # Hybrid GPU + ASUS ROG detection
bash tests/test_validate.sh      # Config validation before install
bash tests/test_surface.sh       # Surface detection, kernel types, inference
bash tests/test_peripherals.sh   # Peripheral detection + inference
bash tests/test_shrink.sh        # Shrink wizard partition resizing
bash tests/test_umpc.sh          # UMPC detection (GPD/Chuwi) + GRUB cmdline
bash tests/test_kernel_config.sh # _patch_kernel_config: xe/i915, pinctrl, Framework EC, promocja =m->=y
bash tests/test_local_scope.sh   # Zmienne `local` referowane spoza deklarującej je funkcji

bash tests/shellcheck.sh         # Lint wszystkich *.sh
```

> Testy zakładają środowisko GNU/Linux (GNU coreutils + GNU sed) — tak jak
> docelowe Gentoo Live ISO. Na macOS/BSD część asercji `test_resume.sh`
> i `test_infer_config.sh` zgłosi fałszywe niepowodzenia (`stat -c`,
> `sed ...; T; q` to rozszerzenia GNU). Uruchamiaj testy na Linuksie.
> `tests/run_all.sh` podstawia wtedy `gsed`/`gstat`/`gtimeout`, a gdy ich brak — te testy
> (oraz `test_shrink.sh` przy BSD `script`) dostają SKIP z powodem zamiast fałszywego FAIL-a.
> CI: `.github/workflows/tests.yml` (ubuntu-latest, ShellCheck + `run_all.sh`) przy pushu do `main`
> i każdym pull requeście.

## Struktura projektu

```
install.sh              — Główny entry point
configure.sh            — Wrapper: tylko wizard TUI
gentoo.conf.example     — Przykładowa konfiguracja z komentarzami

lib/                    — Moduły biblioteczne (sourcowane, nie uruchamiane)
├── secureboot.sh       — Secure Boot MOK signing (keygen, sbsign, shim, enrollment)
├── desktop.sh          — KDE Plasma / GNOME, SDDM/GDM, PipeWire, GPU drivers
└── ...                 — hardware, disk, kernel, portage, config, etc.
tui/                    — Ekrany TUI (każdy = funkcja, return 0/1/2)
data/                   — Bazy danych, motyw TUI, bundled gum binary
presets/                — Gotowe presety
hooks/                  — Hooki (*.sh.example)
tests/                  — Testy + shellcheck.sh + run_all.sh (runner zbiorczy)
docs/                   — HARDWARE.md + notatki per-urządzenie (POCKET4, X1NANO, FRAMEWORK12)
```

> Backlog projektu żyje jako **Issues w Forgejo**
> (`https://git.szoniu.pl/szoniu/gentoo/issues`), nie jako `TODO.md` w repo.

## FAQ

**P: Jak długo trwa instalacja?**
Zależy od CPU i łącza. `dist-kernel` (binarny) to ~30-60 min. `genkernel` (kompilacja) to 1-3h. Kompilacja KDE Plasma / GNOME to dodatkowe 1-4h.

**P: Mogę zainstalować na VM?**
Tak, ale upewnij się że VM jest w trybie UEFI. W VirtualBox: Settings → System → Enable EFI. W QEMU: dodaj `-bios /usr/share/ovmf/OVMF.fd`.

**P: Co jeśli mam Secure Boot?**
Installer obsługuje Secure Boot przez MOK (Machine Owner Key) signing. W ekranie 12 wizarda możesz włączyć generowanie kluczy MOK, automatyczne podpisywanie kerneli i konfigurację shim. Po pierwszym restarcie MokManager poprosi o zatwierdzenie klucza (hasło: `gentoo`). Alternatywnie możesz wyłączyć Secure Boot w BIOS.

**P: Mogę użyć innego live ISO niż Gentoo?**
Tak, dowolne live ISO z Linuxem zadziała, pod warunkiem że ma `bash`, `git`, `sfdisk`, `gpg` i `wget` albo `curl`. Do btrfs albo XFS potrzebuje też `mkfs.btrfs` i `btrfs` albo `mkfs.xfs`; czego nie ma, tego kreator nie proponuje. Installer ma zaszyty `gum` jako backend TUI, więc `dialog`/`whiptail` nie jest wymagany. Ubuntu/Fedora live zazwyczaj mają wszystko albo można doinstalować.

**P: Co jeśli `gum` nie działa?**
Installer automatycznie użyje `dialog` lub `whiptail` jako fallback. Możesz też wymusić fallback: `GUM_BACKEND=0 ./install.sh`. Na większości live ISO `dialog` jest dostępny domyślnie, a jeśli nie: `apt install dialog` (Debian/Ubuntu), `pacman -S dialog` (Arch), `dnf install dialog` (Fedora).

**P: Mam multi-boot (kilka Linuxów). Po aktualizacji kernela inne systemy zniknęły z GRUB.**
Ostatni zainstalowany GRUB jest master bootloaderem. Po aktualizacji kernela w dowolnym systemie trzeba odświeżyć GRUB:

```bash
sudo grub-mkconfig -o /boot/grub/grub.cfg
```

Wystarczy uruchomić z dowolnego systemu, który ma GRUB + os-prober. Jeśli używasz `~/dotfiles` aktualizatora, robi to automatycznie.

**P: Zapomniałem odświeżyć GRUB i po restarcie nie widzę innych systemów.**
Systemy dalej są na dysku — nic nie zostało usunięte. Wystarczy:

1. Uruchom dowolny z widocznych systemów
2. Upewnij się że `os-prober` jest zainstalowany (`emerge sys-boot/os-prober` / `xbps-install os-prober` / `apk add os-prober`)
3. Uruchom `sudo grub-mkconfig -o /boot/grub/grub.cfg`
4. Restart — wszystkie systemy powinny być widoczne

Jeśli żaden system nie startuje (uszkodzony GRUB), boot z Live USB i napraw z chroot:

```bash
mount /dev/<root-partycja> /mnt
mount /dev/<esp> /mnt/efi
mount --rbind /dev /mnt/dev && mount --rbind /sys /mnt/sys && mount -t proc /proc /mnt/proc
chroot /mnt grub-mkconfig -o /boot/grub/grub.cfg
```
