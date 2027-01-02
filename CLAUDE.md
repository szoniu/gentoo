# CLAUDE.md — Kontekst projektu dla Claude Code

> Szczegóły wsparcia sprzętowego (Surface, ASUS ROG/hybrid GPU, UMPC/GPD/Chuwi, Secure Boot, peripherals, kernel hardware patches, AMD GPU+xorg, BitLocker) są w **[docs/HARDWARE.md](docs/HARDWARE.md)**. Ten plik trzyma architekturę, polityki budowania i pułapki.
> Notatki per-urządzenie z realnych instalacji na **GPD Pocket 4** (rola/kierunek OS, twarde fakty sprzętowe, pułapki resume, historia bugfixów, otwarte TODO) → **[docs/POCKET4.md](docs/POCKET4.md)**.
> **ThinkPad X1 Nano Gen 1** (fingerprint + WWAN, instalacja **przez SSH**) → **[docs/X1NANO.md](docs/X1NANO.md)**. Gdy user pisze „instalujemy na x1 nano" — przeczytaj ten plik i przeprowadź go przez **checklistę post-deploy** po pierwszym boocie (instalator kończy się przed nią).
> **Framework Laptop 12 (Core Series 3 / Wildcat Lake, 2026)** → **[docs/FRAMEWORK12.md](docs/FRAMEWORK12.md)**. Nowa platforma Intela: iGPU Xe3 wymaga sterownika `xe`, NIE `i915`, a producent podaje kernel ≥ 7.1 jako próg. Gdy user pisze „instalujemy na framework 12" — przeczytaj ten plik **przed** wypaleniem pendrive'a (kluczowa decyzja to wersja kernela na live ISO).

## Co to jest

Interaktywny TUI installer Gentoo Linux w Bashu. Cel: sklonować repo z dowolnego live ISO, uruchomić `./install.sh` i zostać przeprowadzonym przez cały proces od partycjonowania dysku po działający desktop (KDE Plasma / GNOME / server). Po awarii: `./install.sh --resume` skanuje dyski i wznawia od ostatniego checkpointu.

## Architektura

### Model dwuprocesowy

1. **Proces zewnętrzny** (`install.sh --install`) — dyski, stage3, przygotowanie chroot
2. **Proces wewnętrzny** (`install.sh __chroot_phase`) — portage, kernel, desktop, bootloader
3. Installer kopiuje się do chroota (`/tmp/gentoo-installer`) i re-invokuje sam siebie

### Struktura plików

```
install.sh              — Entry point, parsowanie argumentów, orchestracja faz
configure.sh            — Wrapper: exec install.sh --configure

lib/                    — Moduły biblioteczne (NIGDY nie uruchamiać bezpośrednio)
├── protection.sh       — Guard: sprawdza $_GENTOO_INSTALLER
├── constants.sh        — Stałe globalne, ścieżki, CONFIG_VARS[]
├── logging.sh          — elog/einfo/ewarn/eerror/die/die_trace, kolory, log do pliku
├── utils.sh            — try (interaktywne recovery, text fallback bez dialog, LIVE_OUTPUT via tee), checkpoint_set/reached/validate/migrate_to_target, is_root/is_efi/has_network/ensure_dns, generate_password_hash, nazwy urządzeń (whole_disk_of, same_device), odczyt konfiguracji z zainstalowanego systemu
├── resume.sh           — Wznowienie: skan dysków, przeliczenie nazw partycji, wybór dysku w kreatorze --resume
├── dialog.sh           — Wrapper gum/dialog/whiptail, primitives (msgbox/yesno/menu/radiolist/checklist/gauge/infobox/inputbox/passwordbox), wizard runner (register_wizard_screens + run_wizard), bundled gum extraction
├── config.sh           — config_save/load/set/get/dump/diff (${VAR@Q} quoting), validate_config()
├── hardware.sh         — detect_cpu/gpu/disks/esp/installed_oses, detect_asus_rog, detect_surface, detect_umpc, detect_bitlocker, peripheral detect_*, serialize/deserialize_detected_oses, get_hardware_summary
├── disk.sh             — Dwufazowe: disk_plan_* → cleanup_target_disk + disk_execute_plan (sfdisk), mount/unmount_filesystems, get_uuid/partuuid, shrink helpers
├── network.sh          — check_network, sync_clock (best effort, never through try), install_network_manager, select_fastest_mirror
├── stage3.sh           — stage3_download/verify/extract, fetch_file (wget albo curl), _stage3_find (podpisana lista z serwera z kreatora, potem distfiles)
├── portage.sh          — generate_make_conf (_write_make_conf), portage_sync, profile/cpuflags, install_extra_packages, GURU/Hyprland/niri/Surface/ROG/peripheral installers
├── kernel.sh           — kernel_install (dist-kernel, genkernel, surface-kernel, surface-genkernel), _patch_kernel_config, _configure_dracut_root
├── bootloader.sh       — bootloader_install, _configure_grub, os-prober mount, _verify_grub_config/_verify_efi_entries
├── secureboot.sh       — secureboot_setup, MOK keygen, kernel signing, shim, enrollment
├── system.sh           — system_set_timezone/locale/hostname/keymap, generate_fstab, install_filesystem_tools, system_create_users, system_finalize
├── desktop.sh          — desktop_install (GPU drivers, KDE Plasma/GNOME, SDDM/GDM, PipeWire, bluetooth, printing, apps)
├── swap.sh             — swap_setup (zram), ensure_build_swap/cleanup_build_swap
├── chroot.sh           — chroot_setup/teardown/exec, copy_dns_info, copy_installer_to_chroot
├── umpc.sh             — umpc_apply_quirks (ALC287 unmute, SDDM greeter rotation, GPD fan note)
├── hooks.sh            — maybe_exec 'before_X' / 'after_X'
└── preset.sh           — preset_export/import (hardware overlay)

tui/                    — Ekrany TUI (każdy plik = jedna funkcja screen_*)
data/                   — Statyczne bazy danych + bundled assets (cpu_march/gpu/mirrors DB,
                          use_flags_desktop, dialogrc, gum.tar.gz, grub-theme/,
                          fprintd-pam-setup.sh — post-boot PAM helper dla OpenRC)
presets/                — Przykładowe konfiguracje
tests/                  — Testy + shellcheck.sh + run_all.sh (runner zbiorczy; standalone, bez root/hardware)
hooks/                  — *.sh.example
TODO.md                 — Planowane ulepszenia
```

### Konwencje ekranów TUI

Każdy ekran to funkcja `screen_*()` która zwraca:
- `0` (`TUI_NEXT`) — dalej
- `1` (`TUI_BACK`) — cofnij
- `2` (`TUI_ABORT`) — przerwij

`run_wizard()` w `lib/dialog.sh` zarządza indeksem ekranu na podstawie return code.

### Konwencje zmiennych konfiguracyjnych

Wszystkie zmienne konfiguracyjne są zdefiniowane w `CONFIG_VARS[]` w `lib/constants.sh`. Kluczowe (instalacja core):
- `INIT_SYSTEM` — systemd/openrc
- `TARGET_DISK` — /dev/sda, /dev/nvme0n1
- `PARTITION_SCHEME` — auto/dual-boot/manual
- `FILESYSTEM` — ext4/btrfs/xfs
- `SWAP_TYPE` — zram/partition/file/none
- `DESKTOP_TYPE` — plasma/gnome/none
- `KERNEL_TYPE` — dist-kernel/genkernel
- `SHRINK_PARTITION` / `SHRINK_PARTITION_FSTYPE` / `SHRINK_NEW_SIZE_MIB` — shrink dual-boot
- `WINDOWS_DETECTED` / `LINUX_DETECTED` / `DETECTED_OSES_SERIALIZED` — multi-boot

Zmienne specyficzne sprzętowo (GPU/Surface/ROG/UMPC/peripherals/Secure Boot) → tabela w **[docs/HARDWARE.md](docs/HARDWARE.md#device-specific-config_vars)**.

### Polityka `~amd64` (testing keywords)

NIGDY nie ustawiać `ACCEPT_KEYWORDS="~amd64"` globalnie — destabilizuje cały system. Zamiast tego per-pakiet w `/etc/portage/package.accept_keywords/`, dodawane w odpowiednim module `lib/` (nie w make.conf). Przykłady: `sys-kernel/gentoo-kernel-bin ~amd64` (kernel.sh), `gui-wm/niri ~amd64` (portage.sh), `sys-kernel/surface-sources ~amd64` (kernel.sh). Nowe pakiety wymagające `~amd64` dodawać tym samym wzorcem.

### Polityka `-march` (data/cpu_march_database.sh + `portage_validate_march`)

`-march` trafia do `COMMON_FLAGS`, więc dziedziczy je **każdy** pakiet. Zła wartość to nie
sub-optymalny kod, tylko albo błąd kompilacji przy pierwszym pakiecie `@world`, albo SIGILL
w losowym miejscu godziny później. Cztery reguły:

1. **Model ID Intela NIE rośnie z generacją.** Arrow Lake-U to `0xB5` (181) — *numerycznie
   starsze* niż Raptor Lake `0xBA` (186). Drabinka `model >= N` w `lookup_cpu_march` jest
   awaryjnym przybliżeniem dla dziur w tablicy, nie regułą.
2. **Arrow Lake-U ≠ `arrowlake`.** To odświeżony Meteor Lake (ten sam compute tile), bez
   AVX-IFMA / AVX-VNNI-INT8 / AVX-NE-CONVERT / CMPCCXADD, które nazwa `arrowlake` implikuje
   w GCC. Wpis `181 → meteorlake` jest w tablicy jawnie, żeby nikt go „nie poprawił".
   Symetrycznie Panther/Wildcat Lake to `pantherlake`, nie `arrowlake`:
   `PTA_PANTHERLAKE = PTA_ARROWLAKE_S & ~(PTA_KL | PTA_WIDEKL)` — te układy **usunęły**
   Key Locker. GCC mapuje `wildcatlake` na `PROCESSOR_PANTHERLAKE` z tą samą maską, ale sama
   nazwa `wildcatlake` wymaga GCC 16, a `pantherlake` działa już od GCC 14 — dlatego w tablicy
   jest `pantherlake`.
3. **Powyżej najnowszego znanego modelu przestajemy zgadywać** — `lookup_cpu_march` zwraca
   `native`. GCC rozwiązuje je z bitów CPUID na maszynie, na której realnie kompilujemy, więc
   nie wymyśli instrukcji, których procesor nie ma. Cena: taki system jest przywiązany do tego
   CPU (przełożenie dysku do starszej maszyny = rebuild `@world`) — akceptowalna, bo dotyczy
   wyłącznie procesora, którego tablica nie zna.

4. **Rdzenie Atom (Silvermont … Tremont, Alder Lake-N) mają numery wymieszane z Core**, więc
   drabinka dawała im AVX2 i AVX-512, których nie mają (gentoo#10). Każdy taki model musi być
   w tablicy jawnie.

`portage_validate_march()` (lib/portage.sh) domyka to w chroocie, zaraz po `portage_sync`
a **przed** czymkolwiek zbudowanym: kompiluje i linkuje trywialny program z wybranym `-march`
(samo `-E` przepuściłoby GCC, które zna nazwę, przy binutils zbyt starym, by złożyć te
instrukcje). Kompilator przyjmuje jednak nazwę każdego procesora, także takiego, którego
w komputerze nie ma, dlatego `_march_missing` porównuje zestawy instrukcji tej nazwy z tymi,
które GCC widzi przy `-march=native`. Porównywane są tylko instrukcje używane bez pytania
(AVX, BMI, SHA…); SGX, Key Locker i PKU wyłącza czasem firmware i to nie jest powód do zamiany.
Gdy nie przechodzi — przepisuje `make.conf` na `native` → `x86-64-v3` →
`x86-64-v2` → `x86-64`, głośno logując zamianę.

### Konfiguracja kernela (per Gentoo Handbook)

- **installkernel**: wymaga `USE="grub"` (`package.use/installkernel`) żeby wiedział, że ma konfigurować GRUB
- **dracut**: wymaga `/etc/dracut.conf.d/root.conf` z `root=UUID=...` żeby initramfs znalazł root filesystem
- **Intel microcode**: `sys-firmware/intel-microcode` instalowany automatycznie na CPU Intel (sprawdzamy `/proc/cpuinfo`)
- **AMD microcode**: `sys-firmware/amd-microcode` instalowany automatycznie na CPU AMD
- **Intel SOF firmware**: `sys-firmware/sof-firmware` instalowany automatycznie na CPU Intel — wymagany dla audio na nowoczesnych ultrabookach (HP Dragonfly, Dell XPS, itp.)
- **PipeWire ALSA**: `media-video/pipewire` wymaga `pipewire-alsa sound-server` w package.use żeby ALSA apps routowały przez PipeWire; globalna flaga `alsa` w USE
- **cpuid2cpuflags**: uruchamiany w fazie portage_sync (PRZED @world) żeby pakiety budowały się z optymalizacjami CPU
- **Hardware patches** (genkernel/surface only): `_patch_kernel_config` robi `localmodconfig` + force-add krytycznych modułów (NVMe, WiFi by vendor, GPU, sensors, …). Pełna lista modułów → **[docs/HARDWARE.md](docs/HARDWARE.md#hardware-patches-kernela-libkernelsh-_patch_kernel_config)**.

### Klawiatura ekranu logowania i pulpitu

`KEYMAP` to nazwa mapy konsoli i do pulpitu nie dociera. `system_set_desktop_keymap` (`lib/system.sh`) po instalacji pulpitu pisze `/etc/X11/xorg.conf.d/00-keyboard.conf`: czyta go SDDM, a `systemd-localed` podaje go Plasmie i GNOME. Na OpenRC nie ma localed, więc Plasma dostaje `/etc/xdg/kxkbrc` (GNOME na OpenRC nie dostaje nic). Nazwy konsoli i XKB się różnią (`uk` to `gb`, `trf` to `tr` z wariantem `f`), dlatego zawsze przez `_xkb_keyboard` (`lib/utils.sh`). Przy cyrylicy pierwszy jest układ `us`, inaczej nie da się wpisać hasła.

**Hasło ma być wpisywane tą samą klawiaturą co później na ekranie logowania**, więc kreator zaraz po wyborze mapy przełącza na nią konsolę (`_use_keymap_now`). Bez tego "y" i "z" na niemieckiej zamieniały się miejscami i nikt by się nie zalogował.

### Time sync (chrony OpenRC)

Systemd ma `timesyncd` w bazie — działa od pierwszego boota. OpenRC nie ma nic — bez time-syncu pierwszy `emerge --sync` po reboocie umie paść na SSL handshake jeśli zegar dryfnął. `system_finalize()` w `lib/system.sh`:

- Tylko dla OpenRC: instaluje `net-misc/chrony`, `rc-update add chronyd default`. Bez `swclock`: cofa on dobry czas z zegara sprzętowego do ostatniego zamknięcia, a przy pierwszym starcie do daty stage3, i bez sieci tak zostaje (`_setup_openrc_clock`)
- Dla systemd: nic — timesyncd wystarczy
- TRIM: systemd ma `fstrim.timer`, OpenRC dostaje `sys-process/cronie` i `/etc/cron.weekly/fstrim` (`_setup_openrc_trim`); świeży system nie ma crona, więc dawny wpis do `crontab` nigdy nie powstawał

### zram na OpenRC (`_write_zram_init_conf`)

`size0` w `/etc/conf.d/zram-init` to liczba MiB bez jednostki. Z `K` na końcu usługa pomijała urządzenie bez błędu i systemy z OpenRC nie miały swapu wcale. Plik z pakietu to przykład z dwoma urządzeniami (drugie to `/tmp` z `noexec`), więc `num_devices=1` ustawiamy sami.

### Polityka pamięci dla emerge (`portage.sh` `generate_make_conf`)

Per-package MAKEOPTS limits są ZAWSZE aplikowane (nie tylko ≤8 GB RAM). Dwie warstwy w `/etc/portage/env/`:

- **`low-memory.conf`** — severe limit `-j${small_jobs}` (1-2 zależnie od RAM) dla pakietów co zjadają 4-8 GB RAM per build job: `net-libs/webkit-gtk`, `dev-qt/qtwebengine`, `dev-lang/rust`, `dev-lang/spidermonkey`
- **`heavy-memory.conf`** — moderate limit `-j${heavy_jobs}` (2-6 zależnie od RAM) dla Qt6/KDE (1-2 GB RAM per cc1plus, pełne `-j17` na 16-thread CPU OOM-killuje cc1plus nawet na 16 GB RAM): qtbase, qtdeclarative, networkmanager-qt, kio, kirigami, ktexteditor, libkscreen, plasma-workspace, plasma-desktop, kwin, plasma-vault, breeze, oxygen, kimageformats (cztery ostatnie: OOM na 12 GB GPD Pocket 4)

**Build swap (`lib/swap.sh` `ensure_build_swap`)**: Skonfigurowany swap (zram/swapfile) aktywuje się dopiero na ZBOOTOWANYM systemie — build w chroocie leci z tym co ma live env. Na 12 GB Pocket 4 = 0 swapu → cc1plus OOM-killed mimo throttle. `ensure_build_swap` dolewa tymczasowy swapfile do **24 GiB total** (RAM+swap) przed fazą chroot, usuwany przez `cleanup_build_swap` po. Idempotentny (sprawdza `swapon --show`). Leży na dysku nowego systemu, więc zostawia miejsce na budowanie (`_build_swap_room`: 14 GiB na system bez pulpitu, bo tyle z zapasem zajmuje w szczycie, 27 GiB z pulpitem, minus to, co już zajęte); na małej partycji bywa mniejszy albo go nie ma. Pułapki naprawione: próg 12 GiB, btrfs COW (`btrfs filesystem mkswapfile`/`chattr +C`), wołany w `_execute_chroot_phase`, zanim zacznie się chroot.

Tier sizing scaled by RAM: >16 GB: small=-j2, heavy=-j6 · 8-16 GB: small=-j2, heavy=-j4 · 4-8 GB: small=-j2, heavy=-j2 · ≤4 GB: small=-j1, heavy=-j1 (dawne `-j4` odwracało progi, gentoo#13). Mapowanie w `/etc/portage/package.env`.

### Plasma/GNOME emerge flags (`lib/desktop.sh`)

`_install_plasma_desktop` i `_install_gnome_desktop` używają `emerge --quiet --autounmask-write --autounmask-continue --keep-going`:
- **`--autounmask-write --autounmask-continue`** — Portage auto-zapisuje USE flag changes (np. `ngtcp2 gnutls` dla samba/kio-extras) i kontynuuje. Bez tego user wpada w try() recovery loop przy każdym change.
- **`--keep-going`** — pojedynczy failed package nie zabija 200+ pakietów emerge. Build idzie dalej, summary failed packages na końcu.

> AMD GPU + xorg-drivers (`-video_cards_radeon/radeonsi/ati` dla xorg-drivers) → szczegóły w **[docs/HARDWARE.md](docs/HARDWARE.md#amd-gpu--xorg-drivers)**.

### Dracut config dla btrfs (`lib/kernel.sh` `_configure_dracut_root`)

Wywoływane **PRZED** `kernel_install_dist` (nie po) — `emerge gentoo-kernel-bin` uruchamia dracut w postinst hook który WYMAGA `/etc/dracut.conf.d/root.conf` żeby zadziałać w chroot kontekście.

Dla btrfs dodaje `rootflags=subvol=@` (lub innego subvol jeśli `BTRFS_SUBVOLUMES` mapuje inny do `/`; przy jawnie pustym układzie nic). Bez tego po reboocie kernel nie znajdzie roota — bootuje na top-level btrfs gdzie tylko subwoluminy widoczne jako foldery.

**GRUB cmdline NIE dubluje rootflags**: `_configure_grub` w `lib/bootloader.sh` celowo NIE wpisuje `rootflags=subvol=@` do `GRUB_CMDLINE_LINUX` — `grub-mkconfig`/`10_linux` sam wykrywa subwol zamontowanego roota i wstrzykuje **właściwy** `rootflags=subvol=<actual>`. Wpisywanie ręczne dawało duplikat (złapane na GPD Pocket 4), a zahardkodowane `@` byłoby błędne dla roota na innym subwolu. `bootloader_install` ma safety net: jeśli po `grub-mkconfig` BRAK `rootflags=subvol=` → wpisuje ręcznie do `/etc/default/grub` i regeneruje. (To osobne od dracut root.conf — dracut to initramfs, to jest kernel cmdline.)

### Wznowienie (`lib/resume.sh`)

- **`--resume` nigdy nie partycjonuje ani nie formatuje** (`_KEEP_DISK` w `tui/progress.sh`): montuje albo kończy komunikatem. Brak punktu `disks`, nieudane montowanie i „nic nie znaleziono” to powody do zatrzymania, nie do nowej instalacji.
- **Gotowego systemu nie wolno nadpisać po cichu.** `--install` zagląda na to, co ma skasować (`_finished_systems`, także gdy nic nie jest zamontowane: na końcu instalacji dysk jest odmontowany przed ostatnim oknem), i wymaga wpisania ERASE; z `--non-interactive` się zatrzymuje. Zamknięta partycja szyfrowana, nieaktywny LVM, root nie do zamontowania i dysk, którego nie da się obejrzeć, liczą się jako „nie da się wykluczyć”. Dual-boot w wolne miejsce pyta tylko o ukończony system. Kreator pyta o ERASE sam. Schemat ręczny niczego nie formatuje, więc nie rusza roota, na którym jest jakikolwiek plik (`_refuse_used_root`, drugi raz po zamontowaniu). Znakiem ukończonego systemu jest punkt kontrolny w /tmp: system używany od dawna mógł go już stracić. `system_finalize` nie kasuje punktów ani konfiguracji: przerwanie w tym miejscu zostawiałoby gotowy system bez śladu. Konfiguracja (hashe) znika dopiero po punkcie `finalize`.
- **Nazwy partycji z zapisanej konfiguracji są nieaktualne po restarcie.** `rebase_on_found_partition` przelicza je od partycji, na której leżą dane. Na tym samym dysku tożsamością jest numer partycji; ESP albo swap na innym dysku tylko po UUID (fstab albo `ESP_UUID`/`SWAP_UUID`), inaczej stop. `ROOT_UUID` mówi, czyja jest konfiguracja.
- **Punkty kontrolne w `/tmp` na dysku to jeszcze nie przerwana instalacja:** ukończony system też je ma (`chroot` albo `finalize` = pomijany), tak samo system, z którego uruchomiono instalator. Czytane jest tylko to, co należy do roota i nie jest dowiązaniem.
- **`dialog_text`, nigdy `echo -e`**: `lsblk` pisze znaki sterujące etykiety jako `\x1b`, a `echo -e` robił z nich prawdziwe: obcy dysk mógł wyczyścić ekran nad pytaniem o ERASE.
- **Nieudany `read` z `/dev/tty` to nie odpowiedź**: zniknął terminal. Bez tego lista pytała w kółko, a pole brało swoją podpowiedź.
- **`has_network` to ping albo port 443 serwera**, bez curl i TLS: zegar jest ustawiany później.
- **Błąd zapisu ESP zatrzymuje instalację** (`_sync_esp`). Dalej szła do końca i zapisywała `finalize`, po którym `--resume` odmawia, a system nie startował. musl mówi "I/O error", glibc "Input/output error".
- **Root zamontowany przed startem:** najpierw odmontowane ESP, potem `--make-rprivate`. Odcięcie z zamontowanym ESP zostawia jego kopię w usługach nośnika na zawsze (zmierzone w dwóch przestrzeniach nazw).
- **Konfiguracja z dysku to dane, nie kod:** `config_load` wykonuje plik jako powłokę, więc `_is_plain_config` wpuszcza tylko linie `NAZWA='wartość'`.
- **Wybór innego dysku w kreatorze `--resume` = nowa instalacja na nim** (`resume_abandon`): stary dysk zostaje nietknięty, razem z punktami kontrolnymi. Ten sam dysk = wznowienie bez pytania o schemat (`_keep_resumed_disk`).
- **Kopia danych z dysku leży we własnym katalogu** (`_RESUME_DIR`), nie w `CHECKPOINT_DIR` z `/tmp`; zwykłe uruchomienie punkty z `/tmp` kasuje, bo nie mówią nic o wybranym dysku.
- `mount_filesystems` przerywa, gdy w `MOUNTPOINT` jest root innego dysku. `checkpoint_set` najpierw zrzuca dane na dysk (`sync -f`).
- **btrfs: `subvol=@` przed top-level** (`_mount_installed_root`). Top-level montuje się zawsze, ale `/tmp` jest w `@`.
- **`stage3_extract` sprząta dysk docelowy, ale `/tmp` zostawia:** są tam punkty kontrolne i konfiguracja, zapisane fazę wcześniej. Po rozpakowaniu woła `mount_filesystems`, bo sprzątanie odmontowuje `@home`, `@var-log` i `@snapshots`.
- **„Nic nie znaleziono” wolno powiedzieć tylko wtedy, gdy naprawdę zajrzano wszędzie:** brak roota, `lsblk` albo `blkid`, partycja nie do zamontowania i zamknięty kontener mają własny komunikat (`RESUME_PROBLEM`, kod 3), bo tamten odsyła do nowej instalacji.
- **Kto opróżnia dysk docelowy, kasuje też punkty faz, których praca właśnie zniknęła** (`checkpoint_drop_from stage3_extract`). Inaczej jądro i konta byłyby pominięte na pustym systemie. Przed `rm -rf` nic nie może być zamontowane pod spodem.
- **Na cudzą partycję zagląda się przez `mount_untouched` … `release_untouched`, nigdy przez `mount -o ro`** (void#56): montowanie do odczytu odtwarza dziennik ext4, xfs i btrfs, czyli zapisuje, a pod zahibernowanym systemem niszczy to jego pliki. Partycja jest tylko do odczytu aż do odmontowania, po Ctrl+C zwalnia ją `cleanup` (`UNTOUCHED_LIST`). Z dziennikiem montowana jest tylko nasza niedokończona instalacja (`_is_resumable`); punkty kontrolne stawia na miejsce `checkpoint_settle`, bo xfs trzyma je do pół minuty w dzienniku. `fsfreeze` zatrzymuje dysk, na którym leży podany katalog, więc nigdy na sucho i tylko na punkcie montowania.
- **Bez dziennika widać mniej, niż jest,** więc „nic tu nie ma” wymaga pustego dziennika (`journal_knows_more`): `--resume` pyta o niezamkniętą partycję, zanim powie, że nic nie znalazł, a tryb ręczny odmawia, zanim ją zamontuje.
- **xfs bez dziennika bywa nie do odczytania** (void#57): katalog z punktami kontrolnymi w połowie zmiany daje błąd, a nie „nie ma”. Dlatego `checkpoint_set` za każdym razem woła `checkpoint_settle`, a gdy mimo to katalogu nie da się otworzyć (`_is_half_written`), `--resume` pyta, czyja to partycja, i dopiero po „tak” odtwarza dziennik.
- **Odpowiedź `dialog_yesno` ma trzy wartości:** 0 tak, 1 nie, wyżej Esc, czyli „wstecz”. `&& x || y` i `if … else` robią z Esc „nie”: tak wyłączało się szyfrowanie. Nigdy w `$(…)`, okno rysuje na stdout. Funkcja, która pokazuje okno, oddaje wynik zmienną, nie przez stdout.
- **Jeden instalator naraz** (`take_lock` w `install.sh`, gentoo#28): `/run/gentoo-installer.pid` z numerem procesu, brany przed logiem i czymkolwiek innym. Numer po zabitym (`kill -9`) nie blokuje, bo liczy się tylko żywy proces `install.sh`. Plik zostaje pusty, nie znika: na nim `flock` rozstrzyga dwa jednoczesne starty. Po `kill -9` samego procesu zewnętrznego faza w chroocie pracuje dalej, więc `--resume` odmawia, dopóki ona żyje. Bez blokady idą `--help`, faza w chroocie (widzi ten sam `/run`) i `--dry-run`, który ma własny log `…-dry-run.log`. Pułapka wyjścia zdejmuje tylko montowania tego procesu (`_CHROOT_MOUNTED`): dawniej samo `--help` obok zabierało trwającej instalacji `/proc` i `/dev`.
- **Wpis UEFI liczy się dopiero, gdy jest aktywny (`*`) i w `BootOrder`**, a na dysku z MBR `blkid` i `efibootmgr` piszą partycję inaczej (`_efi_entries_here`).
- **Czego dysk nie mówi, o to się pyta:** partycja swap dopiero po „tak”, chyba że na dysku nie ma niczego poza naszym rootem, ESP i swapem (`_disk_is_ours`; zaszyfrowany sąsiad nie ma nazwy, a swap ma), subwolumin spoza układu z pytaniem o punkt montowania (puste = zostaw), a brak swapu przed jego fazą to „nie wiadomo”, nie `none`. Inny system na tym samym dysku znaczy dual-boot (`scheme_from_neighbours`).
- **Po `useradd` i `chpasswd` przerwanych odcięciem prądu zostaje kopia `/etc/shadow` z hashami** (`shadow.cioXXXXXX`, w starszych wersjach `shadow+`) i blokada, przez którą `useradd` odmawia pracy. Sprząta je `_drop_account_leftovers`. Próba z prawdziwymi narzędziami: `tests/e2e/accounts.sh` (Docker).
- **Pusta lista modułów jądra po odcięciu prądu Gentoo nie dotyczy** (zmierzone 30.12.2026): powtórzona faza robi `emerge` od nowa, `gentoo-kernel-bin` odbudowuje `modules.dep` przed obrazem. Sam `dracut` z pustą listą daje obraz bez modułów i kod 0, więc nie wołaj go bez `depmod`.
- **`os-prober` w Gentoo montuje każdy btrfs do zapisu** (łatka `btrfs-subvolume-detection`, 1.85), więc na czas `grub-mkconfig` cudze btrfs są zablokowane (`_lock_neighbours`). Znajduje mimo to te same systemy, także nagle wyłączony, z dobrym subwoluminem: taki widzi przez nasz podgląd bez dziennika, więc jedno bez drugiego nie wystarcza (`tests/e2e/os-prober.sh`). System z wpisami w `/boot/loader/entries` (Fedora) nie dostaje na btrfs wpisu ani z blokadą, ani bez. W gotowym systemie blokady nie ma: przed `grub-mkconfig` inne systemy muszą być wyłączone bez hibernacji.
- **Hibernacja, własna i cudza** (zmierzone 31.12.2026, jądro 6.18, dracut 112, systemd 261, elogind 255). Na OpenRC moduł `resume` z dracuta bez `resume=` bierze sesję z dowolnej partycji wymiany na dowolnym dysku, a jądro kasuje tę, której nie umie użyć; dlatego `_configure_grub` pisze `resume=PARTUUID=` z własną partycją albo `noresume`. elogind czyta `noresume` i nie proponuje wtedy hibernacji; bez niego przy pliku wymiany mówi „yes” i pada z „Invalid argument”. **Na systemd nie wolno pisać `noresume`:** miejsce sesji zna ze zmiennej UEFI, także w pliku wymiany, cudzych nie rusza, a `noresume` wyłącza mu hibernację (tak zrobił PR 32). Tylko `dist-kernel`: pozostałe jądra, także `surface-kernel`, buduje genkernel, w jego obrazie nie ma systemd, więc dostają to co OpenRC. Nośnik Gentoo kasuje cudzą sesję i na to instalator nie ma wpływu, dlatego ostrzega README.
- **„Nic nie znaleziono” znaczy, że naprawdę niczego nie ma.** Systemu szuka się w każdym subwoluminie btrfs (`_os_releases`), nie według listy nazw. Czego nie da się przeczytać, jest w `UNREADABLE_PARTITIONS` i wymaga `ERASE`, jak LUKS.
- **Testy zaślepiają polecenia** (`lsblk`, `mount`, `findmnt`, `blkid`), nie funkcje instalatora, i w kodzie nie ma gałęzi „tylko dla testów”: osobna droga ukrywała błędy samego montowania.

### gum TUI backend

Trzeci backend TUI obok `dialog` i `whiptail`. Statyczny binary zaszyty w repo jako `data/gum.tar.gz` (gum v0.17.0, ~4.5 MB). Zero zależności od sieci.

- **Ekstrakcja**: `_extract_bundled_gum()` w `lib/dialog.sh` rozpakowuje do nowego katalogu z `mktemp -d` (`_GUM_DIR`, tylko dla tego przebiegu), kasuje go `remove_bundled_gum` w pułapce wyjścia. Nigdy stała nazwa pod `/tmp`: root uruchomiłby program, który ktoś tam podłożył (void#47). Woła go funkcja powłoki `gum()`, a **`PATH` zostaje bez zmian**: nazwę katalogu widzi każdy, w chroocie i po skasowaniu jest wolna, więc katalog założony pod nią podstawiałby rootowi każde polecenie
- **Priorytet detekcji**: gum > dialog > whiptail (`_detect_dialog_backend`). Opt-out: `GUM_BACKEND=0`. Uszkodzony tarball → automatyczny fallback
- **Theme**: `_setup_gum_theme()` — env vars (`GUM_CHOOSE_*`/`GUM_INPUT_*`/`GUM_CONFIRM_*`) z cyan (6) accent, matchując `data/dialogrc`
- **Kluczowy mechanizm**: Desc→tag mapping. `--label-delimiter` jest zepsuty w gum 0.17.0 (nigdy nie zwraca tagów). Zamiast tego osobne tablice `gum_tags[]`/`gum_descs[]`, wyświetlamy tylko opisy, po wyborze mapujemy opis z powrotem na tag. Dotyczy menu/radiolist/checklist
- **Terminal response handling**: `COLORFGBG="15;0"` zapobiega OSC 11, `stty -echo` przy init, `_gum_drain_tty()` czyści bufor /dev/tty przed każdym choose
- **Chroot**: gum nie potrzebny wewnątrz chroota — `try()` ma text fallback, wizard działa w outer process

### Dwufazowe operacje dyskowe

1. `disk_plan_auto()` / `disk_plan_dualboot()` — buduje `DISK_ACTIONS[]` + `DISK_STDIN[]`
2. `disk_execute_plan()` — iteruje i wykonuje przez `try` (stdin piped dla sfdisk)

**Numer partycji w dual-boot NIE jest wyliczany arytmetycznie.** W GPT numer = indeks wpisu w tablicy, a skasowanie partycji zostawia DZIURĘ (Windows Disk Management, gparted i fdisk nie renumerują reszty). `sfdisk --append` wypełnia PIERWSZY WOLNY slot, nie „najwyższy + 1". Zweryfikowane na obrazie GPT z partycjami 1,2,4: stare `liczba+1` dawało 4 (partycja ISTNIEJĄCA), a `--append` utworzył numer 3 — czyli `mkfs` leciał na cudze dane, a realna partycja Gentoo zostawała niesformatowana. Dlatego `disk_plan_dualboot` robi snapshot listy partycji (`_DUALBOOT_PARTS_BEFORE`), **odracza `mkfs`**, a `_disk_resolve_appended_root` po `partprobe` bierze RÓŻNICĘ i wymaga dokładnie jednego nowego urządzenia (inaczej `die`), sprawdzając dodatkowo brak sygnatury FS (`blkid`) i rozmiar ≥ `GENTOO_MIN_SIZE_MIB`.

**`validate_config` nie obejmuje `--resume`** — wołają ją podsumowanie kreatora i `require_valid_config` przy `--install` (gentoo#18); konfiguracja odtworzona z dysku nie ma hashy, więc by nie przeszła. Wszystko, co musi być pewne (obsługiwany `FILESYSTEM`, przynależność partycji do `TARGET_DISK`, nośnik live), sprawdzaj w `lib/disk.sh`, nie tylko w walidatorze.

**Resolver nowej partycji patrzy WYŁĄCZNIE na `TYPE=part`.** `lsblk -l` spłaszcza całe poddrzewo, więc holdery LVM/crypt/mdraid nad partycjami też się w nim znajdą — a `disk_execute_plan` woła `partprobe` tuż przed resolverem, czyli dokładnie to, co skłania udev do automatycznej aktywacji grupy woluminów nieaktywnej w chwili snapshotu. Taki węzeł dm jako „jedyne nowe urządzenie" skierowałby `mkfs` na żywy system plików.

**Akcje krytyczne (`DISK_CRITICAL[]`).** Akcję, po której następuje krok destrukcyjny, dodaje się przez `disk_plan_add_critical` / `disk_plan_add_stdin_critical`. `disk_execute_plan` uruchamia ją z `TRY_NO_CONTINUE=1`, więc `try()` NIE oferuje „continue" — pominięcie nieudanego shrinku systemu plików, po którym i tak obcinany jest wpis w tablicy partycji, to prosta droga do utraty danych. Każdy shrink kończy się read-backiem rozmiaru (narzędzie potrafi zwrócić 0, zrobiwszy mniej, niż proszono), a `e2fsck` traktuje kody 1/2 jako sukces (naprawił błędy / zalecany reboot).

Partycjonowanie używa `sfdisk` (util-linux) — atomowy skrypt stdin zamiast sekwencyjnych wywołań. Jedna komenda `sfdisk` tworzy GPT label + wszystkie partycje naraz. `disk_plan_add_stdin()` przechowuje dane stdin w `DISK_STDIN[]` (tablica równoległa do `DISK_ACTIONS[]`).

### Checkpointy

`checkpoint_set "nazwa"` tworzy plik w `$CHECKPOINT_DIR`. `checkpoint_reached "nazwa"` sprawdza. Po zamontowaniu dysku docelowego `checkpoint_migrate_to_target()` przenosi checkpointy z `/tmp` na `${MOUNTPOINT}/tmp/gentoo-installer-checkpoints/` — znikają automatycznie przy reformatowaniu dysku.

Wznowienie po awarii: `screen_progress()` sprawdza istniejące checkpointy i pyta użytkownika czy wznowić. `checkpoint_validate()` weryfikuje artefakty faz (np. czy stage3 jest rozpakowany, czy make.conf istnieje) — nieważne checkpointy są usuwane.

**`--resume` mode**: `try_resume_from_disk()` w `lib/resume.sh`. Zwraca: 0 = config + checkpointy, 1 = tylko checkpointy, 2 = nic, 3 = bez odpowiedzi (powód w `RESUME_PROBLEM`). `_save_config_to_target()` w `tui/progress.sh` zapisuje config na dysk docelowy po fazie partycjonowania, razem z UUID-ami partycji.

**Config inference (rc=1)**: Gdy `--resume` znajdzie checkpointy ale nie config, `infer_config_from_partition()` odczytuje konfigurację z plików na partycji: `/etc/fstab`, `make.conf` (GPU, CPU, init, mirror), `/etc/hostname`, `/etc/timezone`, `/etc/locale.gen`, `/etc/vconsole.conf`, `package.accept_keywords/` (kernel type), `repos.conf/guru.conf`. Zwraca 0 jeśli wystarczające (ROOT, ESP, FILESYSTEM, DISK, INIT_SYSTEM), 1 jeśli nie — wtedy wizard z pre-filled values.

### Funkcja `try`

`try "opis" polecenie args...` — na błędzie wyświetla menu Retry/Shell/Continue/Log/Abort. Każde polecenie które może się nie udać MUSI iść przez `try`.

Dwa tryby działania:
- **Normalny**: output komendy → log file (silent). Dialog UI dla menu recovery.
- **`LIVE_OUTPUT=1`**: output komendy → `tee` (terminal + log). Ustawiany w fazie chroot.

Gdy `dialog` nie jest dostępny (np. wewnątrz chroota stage3), `try()` używa prostego textowego menu: `(r)etry | (s)hell | (c)ontinue | (a)bort`.

### Walidacja konfiguracji

`validate_config()` w `lib/config.sh` — lekka walidacja PRZED rozpoczęciem instalacji. Wywoływana na wejściu do `screen_summary()`. Jeśli walidacja się nie powiedzie, wyświetla listę błędów i zwraca `TUI_BACK`. Sprawdza:
1. **Wymagane zmienne** — INIT_SYSTEM, TARGET_DISK, FILESYSTEM, HOSTNAME, TIMEZONE, LOCALE, KERNEL_TYPE, GPU_VENDOR, USERNAME, ROOT_PASSWORD_HASH, USER_PASSWORD_HASH
2. **Wartości enum** — INIT_SYSTEM ∈ {systemd, openrc}, FILESYSTEM ∈ {ext4, btrfs, xfs}, itd.
3. **Format** — HOSTNAME (RFC 1123), LOCALE (xx_XX.UTF-8)
4. **Block devices** — TARGET_DISK, ESP_PARTITION, ROOT_PARTITION (pomijane w `DRY_RUN=1`)
5. **Spójność cross-field** — SWAP_TYPE=partition → SWAP_SIZE_MIB > 0, dual-boot → ESP_PARTITION

## Uruchamianie testów

Wszystkie testy są standalone — nie wymagają root ani hardware. Używają `DRY_RUN=1` i `NON_INTERACTIVE=1`. **Wymagają GNU coreutils + GNU sed** (środowisko docelowe = Gentoo Live ISO). Na macOS/BSD `test_infer_config.sh` (`sed '...; T; q'` GNU-only `T`) zgłaszają fałszywe FAIL-e — weryfikację rób na Linuksie. `test_kernel_config.sh` radzi sobie sam: wykrywa nie-GNU `sed` i podstawia `gsed` przez shim w `PATH` (bez `gsed` → czysty SKIP zamiast fałszywego FAIL-a) — wzorzec do skopiowania, gdy kolejny test uderzy w ten sam problem.

```bash
bash tests/run_all.sh            # Wszystkie test_*.sh + shellcheck.sh po kolei; PASS/FAIL/SKIP per plik, kod 1 przy FAIL
bash tests/run_all.sh --no-shellcheck  # bez lintu (CI: osobny krok)

bash tests/test_config.sh        # Config round-trip, wartości czytane, nigdy wykonywane, właściciel pliku w /tmp (90 assertions)
bash tests/test_hardware.sh      # CPU march + GPU database (50 assertions)
bash tests/test_disk.sh          # Disk planning dry-run with sfdisk, nazwy partycji (27 assertions)
bash tests/test_makeconf.sh      # make.conf generation (35 assertions)
bash tests/test_build_memory.sh  # Liczba zadań i plik wymiany na czas budowania przy małej pamięci i małym dysku (12 assertions)
bash tests/test_checkpoint.sh    # Checkpoint validate + migrate (26 assertions)
bash tests/test_resume.sh        # Wznowienie: skan, cudze i ukończone systemy, nazwy partycji po zmianie dysków (135 assertions)
bash tests/test_progress.sh      # Kiedy dysk wolno partycjonować, a kiedy nigdy (75 assertions)
bash tests/test_resume_flow.sh   # --resume od wiersza poleceń po kreator, dane wznowienia na dysku, sprawdzenie pliku przy --install (75 assertions)
bash tests/test_second_run.sh    # Drugi instalator obok trwającego: odmowa, --help i --dry-run bez skutków, blokada po kill -9 (57 assertions)
bash tests/test_untouched.sh     # Zaglądanie na cudze partycje niczego nie zapisuje (117 assertions)
bash tests/test_void47.sh        # Z listy void#47: etykieta dysku, utrata terminala, sieć bez pinga, błąd zapisu ESP, root zamontowany wcześniej (19 assertions)
bash tests/test_gum_keys.sh      # Enter przed narysowaniem okna gum, stan terminala po wyjściu (62 assertions)
bash tests/test_bundled_gum.sh   # Skąd jest uruchamiany gum: nowy katalog w każdym przebiegu, `PATH` bez zmian, sprzątanie po Ctrl-C i błędzie (26 assertions)
bash tests/test_preflight.sh      # Sieć i DNS bez pinga, flaga dbus dla NetworkManagera, odmowa przy 32-bitowym UEFI, zegar, programy na nośniku (46 assertions)
bash tests/test_users.sh          # Faza kont, także uruchomiona drugi raz (8 assertions)
bash tests/test_efi_entry.sh      # Wpis UEFI dla tej partycji, także po wcześniejszej instalacji; shim: wpis, plik, GRUB (34 assertions)
bash tests/test_multiboot.sh     # Multi-boot: detekcja OS-ów, LUKS/LVM, wykluczenia EFI, nośnik live (dm/loop), pomijanie ESP nośnika, czyszczenie po wipe (68 assertions)
bash tests/test_infer_config.sh  # Config inference from installed system (66 assertions)
bash tests/test_hybrid_gpu.sh    # Hybrid GPU + ASUS ROG (laptopy, nie płyty główne) + recommendation (34 assertions)
bash tests/test_validate.sh      # Config validation before install: nośnik live, detekcja poza kreatorem, override związany z dyskiem, układ btrfs, wartości nie do wczytania (58 assertions)
bash tests/test_stage3.sh        # Podpis i suma stage3 na prawdziwym gpg: podrobiony plik, klucz, także odwołany, wznowienie po odmowie, wybrany serwer i data listy (151 assertions)
bash tests/test_secrets.sh       # Hashe haseł: nie w logu ani w argumentach, w presecie tylko na życzenie, log i preset 0600 (20 assertions)
bash tests/test_preset_wizard.sh # Kreator po presecie: przeskok, droga wstecz, pakiety, btrfs, czekanie po sfdisk, gum, zapis presetu (106 assertions)
bash tests/test_shrink.sh        # Shrink + dual-boot: akcje krytyczne, read-back, resolver nowej partycji, konsumpcja TRY_NO_CONTINUE na pty, realny parser sfdisk (78 assertions)
bash tests/test_surface.sh       # Surface detection, config vars, kernel types, inference (25 assertions)
bash tests/test_peripherals.sh   # Peripheral detection, config vars, inference (38 assertions)
bash tests/test_umpc.sh          # UMPC detection (GPD/Chuwi) + GRUB cmdline (36 assertions)
bash tests/test_openrc.sh        # TRIM co tydzień i notatka o czytniku linii papilarnych na OpenRC (9 assertions)
bash tests/test_hibernation.sh   # Gdzie start szuka uśpionej sesji: własna partycja wymiany, nigdzie, a na systemd nic nie mówimy (19 assertions)
bash tests/test_swap_file.sh     # Plik wymiany w fstab, także gdy faza biegnie drugi raz (3 assertions)
bash tests/test_zram_openrc.sh   # Co usługa zram-init robi z naszą konfiguracją (6 assertions)
bash tests/test_timezone.sh      # Wybrana strefa czasowa na /etc/localtime ze stage3, systemd i OpenRC (12 assertions)
bash tests/test_openrc_clock.sh  # Zegar na OpenRC: chrony bez swclock (3 assertions)
bash tests/test_compositors.sh   # Hyprland i niri: pakiety, konfiguracja, Waybar, konto, stary preset z Noctalią (51 assertions)
bash tests/test_overlays.sh      # Nakładki pod własną nazwą, pakiety, które są tylko w GURU, rozpoznanie przez --resume (9 assertions)
bash tests/test_desktop_keymap.sh # Klawiatura w kreatorze, na ekranie logowania i pulpicie: nazwy konsoli i XKB, warianty, cyrylica, OpenRC (56 assertions)
bash tests/test_kernel_config.sh # _patch_kernel_config: promocja =m→=y, brak downgrade'u, WWAN/IOSM, xe/i915, pinctrl, Framework EC, idempotencja (41 assertions)
bash tests/test_local_scope.sh  # Zmienne `local` referowane spoza deklarującej je funkcji — cała lib/ + tui/ (2 assertions)

bash tests/e2e/atoms.sh          # Czy każdy pakiet z instalatora jeszcze istnieje i nie jest zamaskowany (sieć, parę sekund); puszczać przed wydaniem i przed instalacją na sprzęcie
bash tests/e2e/full.sh openrc-ext4 # Cała instalacja w maszynie od pustego dysku, start, kontrola od środka, na życzenie odcięty prąd i --resume (ok. godziny); opis i presety: tests/e2e/README.md
bash tests/e2e/accounts.sh       # Konto i hashe po odcięciu prądu, prawdziwe useradd i chpasswd (Docker)
bash tests/e2e/look.sh           # TYLKO w maszynie testowej, jako root: sumy ext4, xfs, btrfs, f2fs i ntfs po zaglądaniu
bash tests/e2e/os-prober.sh      # TYLKO w maszynie testowej: prawdziwy os-prober z łatkami Gentoo obok systemów na btrfs
bash tests/shellcheck.sh         # Lint wszystkich *.sh (severity=warning, excl. SC1091/2034/2154/1090/2155)
```

Pojedynczy test = uruchom jego plik bezpośrednio (`bash tests/test_<x>.sh`). Całość: `bash tests/run_all.sh` (Forgejo #5) — nowy `tests/test_*.sh` wchodzi do niego sam (glob). Status pliku: kod ≠ 0 albo `Failed:` > 0 → FAIL; `SKIP:` na początku linii bez `Passed:` → SKIP. Test, który wymaga narzędzia GNU, dopisujesz do `GNU_REQUIREMENTS` w runnerze (dziś `test_infer_config.sh` — sed, `test_resume.sh` — stat, `test_shrink.sh` — timeout i util-linux `script`): runner podstawia `g<narzędzie>`, a bez niego daje SKIP z powodem. CI: `.github/workflows/tests.yml` (push do `main`, pull request; ubuntu-latest).

## Znane wzorce i pułapki

- **Przeskok presetu staje na `screen_user_config`**, gdy brakuje czegoś z `ACCOUNT_VARS` (`lib/constants.sh`), a potem idzie na podsumowanie. Wstecz z tego ekranu kończy przeskok.
- **Droga wstecz omija `screen_preset_save`** (`run_wizard`): „No” wracało tam na podsumowanie z błędami. Samo Esc nie wystarcza, bo whiptail 0.52.24 go nie obsługuje. Kody `dialog_yesno`: „No” 1, Esc 128 (gum) albo 255 (dialog).
- **Nazwę partycji składa tylko `disk_partition <dysk> <numer>`** (`lib/disk.sh`): `/dev/sda1`, ale `/dev/nvme0n1p1`.
- **Krok do zrobienia po pierwszym starcie idzie do `/root/POST-INSTALL-NOTES.txt`**, nie tylko przez `ewarn`: log instalacji przewija setki pakietów i nikt go potem nie czyta.
- **Ekran nie może zgubić wartości z presetu:** zaznaczenia i podpowiedzi bierz ze zmiennej, nie ze stałej.
- **gum dzieli `--selected` po przecinkach** — w opisach poprzedza je `\,`.
- **`BTRFS_SUBVOLUMES`: brak zmiennej = układ domyślny (uzupełnia `config_load`), jawnie pusta = bez subwolumenów.** `mount_filesystems` rozpoznaje istniejące `@` i zapisuje je jako `@:/`. O położenie roota pytaj tylko `btrfs_root_on_subvolume()` (`lib/utils.sh`). **Root zawsze na `@`**: tak szukają go GRUB, fstab, initramfs i `--resume`, więc inny układ (`root:/`, brak punktu montowania, `/etc` osobno) odrzuca `btrfs_layout_problem` w kreatorze, w `validate_config` i przed ruszeniem dysku (gentoo#11). Chroot dostaje wynik `config_save`, nie kopię `CONFIG_FILE` sprzed partycjonowania.
- **Czekanie na węzły jest w pętli `disk_execute_plan`, zaraz po `sfdisk`**, nie po niej: `mkfs` to następna pozycja tej samej listy.
- `(( var++ ))` przy var=0 zwraca exit 1 pod `set -e` → zawsze dodawać `|| true`
- `lib/constants.sh` używa `: "${VAR:=default}"` zamiast `readonly` żeby testy mogły nadpisywać
- `lib/protection.sh` sprawdza `$_GENTOO_INSTALLER` — testy muszą to exportować
- **Preset nie ma hashy haseł, chyba że ktoś o nie poprosi** (`preset_export <plik> with-passwords`, decyzja z 31.12.2026), a wczytany bez nich zeruje hasła z sesji: należą do innego użytkownika.
- `config_save` używa `${VAR@Q}` (bash 4.4+) do bezpiecznego quotingu, tworzy plik z `umask 077` (zawiera hashe haseł)
- **`config_load` wykonuje tylko to, co przepuści `_config_plain_lines`:** znane CONFIG_VARS, których WARTOŚĆ też jest zwykłym tekstem (`'…'`, `$'…'`, `"…"` bez niczego do rozwinięcia, zwykłe słowo). Jedna inna linia i z pliku nie jest wczytywane nic. Samo sprawdzanie nazwy wykonywało jako root `HOSTNAME=x$(…)` z pliku podłożonego w `/tmp` (gentoo#27).
- **Zwykły tekst też bywa wykonany później**, więc `_config_values_fit` patrzy na wartości: bash liczy `a[$(…)]` w `[[ x -le 0 ]]`, a `/etc/conf.d/*`, `/etc/default/grub` i `make.conf` są czytane jak powłoka. Nowa zmienna liczbowa idzie na listę rozmiarów, nowa z dowolnym tekstem na listę wyjątków. `validate_config` pyta o to samo, bo wartości z kreatora wczytuje dopiero chroot, już po partycjonowaniu.
- **Plik o stałej nazwie w `/tmp` musi należeć do roota albo do osoby, która uruchomiła `sudo` lub `doas`** (`config_is_ours`), i nikt inny nie może do niego pisać. Zwykłe wartości wystarczą do szkody: inny dysk, hash cudzego hasła. Plik podany przez `--config` jest brany zawsze. Po `su` nie wiadomo, kto prosił: trzeba podać nazwę.
- **`[[:space:]]` to nie to, na czym bash dzieli słowa:** CR, VT i FF przed `#` nie zaczynają komentarza. We wzorcach tylko spacja i tabulacja, a komentarze nie idą dalej.
- Dialog: `2>&1 >/dev/tty` (dialog) vs `3>&1 1>&2 2>&3` (whiptail) — oba obsłużone w `lib/dialog.sh`
- Pliki lib/ NIGDY nie są uruchamiane bezpośrednio — zawsze sourcowane
- **`$*` vs `"$@"` vs `printf '%q '`**: Gdy komenda jest budowana jako string i później wykonywana przez `bash -c`, `$*` traci quoting argumentów ze spacjami (np. `"EFI System Partition"` → trzy osobne tokeny). Rozwiązanie: `printf '%q ' "$@"` zachowuje quoting. Dotyczy: `disk_plan_add()`, `disk_plan_add_stdin()`, `chroot_exec()`, `dialog_prgbox()`. Bezpośrednie wykonanie (`"$@"`) nie ma tego problemu.
- **Interpolacja zmiennych w stringach innych języków**: Nie wstawiać zmiennych bashowych bezpośrednio w kod Pythona/Perla. Znaki specjalne mogą złamać składnię lub umożliwić injection. Przekazywać przez zmienne środowiskowe (`GENTOO_PW="${password}" python3 -c "...os.environ['GENTOO_PW']..."`).
- **`grep -oP` (PCRE) niedostępny w stage3 Gentoo**: `grep` w stage3 jest skompilowany bez PCRE. Zawsze POSIX: `sed 's/.*\[//;s/\].*//'` zamiast `grep -oP '\[\K[^]]+'`.
- **Gentoo `.DIGESTS` format**: Plik jest GPG clearsigned. Sekcja BLAKE2B jest PRZED SHA512. Parsowanie SHA512: `awk` z tracking sekcji (`/^# SHA512/ { in_sha512=1 }`), nie `grep | head -1` (złapie BLAKE2B).
- **`gpg --verify` mówi tylko, że w pliku JEST dobry podpis** (gentoo#9): nie że podpisany jest cały plik ani czyj to podpis. Suma dopisana przed podpisaną częścią i podpis dowolnym kluczem roota przechodziły. Sumy bierz z `_stage3_signed_text` (sam podpisany tekst, własna baza kluczy, `GOODSIG` + odcisk `GENTOO_GPG_KEY`), nigdy wprost z `.DIGESTS`. Trzy wyniki, nie dwa: zły podpis albo suma = plik skasowany (`--resume` znalazłby go znowu); podpisu nie da się sprawdzić (zegar poza ważnością klucza, pełny `/tmp`) = plik zostaje i powód na ekranie; klucza brak albo jego kopia nie zna podklucza = ponów albo przerwij, bez „continue". Źródła po kolei: serwer kluczy, lista po HTTPS, a kopia z nośnika albo bazy roota tylko wtedy, gdy oba milczą, z ostrzeżeniem: ona nie wie, że klucz został odwołany (`_stage3_get_key`).
- **Lista `latest-stage3-*.txt` też jest podpisana i ma datę (`# ts=`)**: bez sprawdzenia serwer mógłby podać prawdziwie podpisane wydanie sprzed lat. Odrzucana jest starsza niż 21 dni (od Gentoo 60), starsza niż instalator (`STAGE3_NOT_BEFORE`, zegar może kłamać), z przyszłości i innego wariantu: podpis nie obejmuje nazwy pliku listy. Pytany jest następny serwer, a ten, którego plik nie przeszedł kontroli, jest przy `--resume` pomijany (gentoo#14).
- **`timeout --foreground` zatrzymuje tylko swoje dziecko.** Funkcja uruchomiona przez `bash -c` zostawia pobieranie jako sierotę, która trzyma potok do `tee`. Dlatego `fetch_file` robi `exec` (`FETCH_EXEC`).
- **Nośnik nie musi mieć `wget`, `dialog`, `mkfs.xfs` ani `mkfs.btrfs`.** Pliki pobiera `fetch_file`, okna rysuje wbudowany gum, a system plików, którego nośnik nie zrobi (`filesystem_tools_missing`), nie jest na liście i zatrzymuje preflight, zanim ruszy dysk.
- **`timeout` bez `--foreground` psuje Ctrl-C:** zakłada własną grupę procesów, a bash czeka z pułapką do końca polecenia (`_stage3_within`).
- **Checkpointy na dysku docelowym**: Po zamontowaniu migrowane z `/tmp` na `${MOUNTPOINT}/tmp/gentoo-installer-checkpoints/`. Reformatowanie dysku automatycznie kasuje checkpointy. Przy wznowieniu `checkpoint_validate()` weryfikuje artefakty przed pominięciem fazy. W chroocie ta sama zmienna przychodzi ze ścieżką gospodarza, więc `main` ustawia ją tam od nowa na `CHECKPOINT_DIR_SUFFIX`; bez tego punkty faz z chroota lądowały w `/mnt/gentoo/mnt/gentoo/tmp/…` i `--resume` ich nie widziało.
- **stderr redirect a dialog UI**: Gdy stderr przekierowany do log file (`exec 2>>LOG`), `dialog` jest niewidoczny (pisze na stderr). `try()` musi tymczasowo przywrócić stderr (fd 4): `if { true >&4; } 2>/dev/null; then exec 2>&4; fi`.
- **`dialog` brak w chroot stage3**: Świeży stage3 nie ma `dialog`. `try()` musi mieć text fallback (`read -r` z `/dev/tty`) zamiast `dialog_menu`. Sprawdzanie: `command -v "${DIALOG_CMD:-dialog}"`.
- **Tworzenie usera/haseł MUSI być przed kernel/desktop**: `system_create_users` była w fazie `users` PO `desktop` (najdłuższa, najbardziej awaryjna faza). Gdy desktop padał, faza `users` nigdy nie ruszała → root z `*` (zablokowany), brak usera → **system bez logowania**. Zablokowało realny GPD Pocket 4. Fix: przeniesione do fazy `users` zaraz po `system_config`, przed `kernel`/`desktop`. Guard: gdy `ROOT_PASSWORD_HASH` puste (resume bez odzyskanych haseł — hashe nie są inferowalne) → `eerror` + NIE ustawia checkpointu `users` (retry zamiast cichego lockoutu). Recovery: Live USB → chroot → `passwd` + `useradd`.
- **Brak checkpointu `disks` ≠ pusty dysk**: przy wznowieniu bez tego punktu dysk nie był montowany, walidacja sprawdzała puste `${MOUNTPOINT}`, kasowała ważne punkty, a potem faza `disks` formatowała albo `stage3_extract` wymazywał system. Dwa razy o mało nie skasowało to systemu na GPD Pocket 4. Teraz `--resume` zawsze montuje najpierw, a gdy się nie da, przerywa. Ścieżka jest jedna: `screen_progress` w `tui/progress.sh`, dla kreatora, `--install` i `--resume`.
- **`/dev/tty` ENXIO w chroocie → recovery menu auto-abortowało**: W fazie chroot proces często NIE ma controlling terminala — `open(/dev/tty)` zwraca ENXIO mimo że `stdin` (fd 0) nadal jest terminalem (dziedziczonym przez `chroot`). Stary text-fallback `try()` czytał TYLKO z `/dev/tty` i na błędzie robił `_reply="a"` → **abort**: każdy fail w chroocie cicho ubijał całą instalację. Fix: próbować `/dev/tty`, potem fallback na `stdin` (`[[ -t 0 ]]`), a gdy nic nie czytelne — `retry` (NIGDY destrukcyjny abort). Tylko jawne `a*` = abort. Złapane na GPD Pocket 4 (plasma-vault fail → pełny teardown).
- **`set -euo pipefail` + `inherit_errexit` + `grep` w `$()`**: `grep` zwraca exit 1 na brak dopasowania. Z `pipefail` cały pipeline failuje, z `inherit_errexit` set -e działa wewnątrz `$()`. `var=$(cmd | grep pattern | head -1)` zabija skrypt PRZED `if [[ -z "$var" ]]`. Rozwiązanie: `|| true` na końcu `$()`.
- **Czyszczenie stanu w kreatorze: `unset`, NIGDY `=""`.** `config_save` zapisuje każdą zmienną, która jest USTAWIONA — także pustą (`[[ -n "${!var+x}" ]]`), a proces w chroocie robi `config_load` NA WIERZCH odziedziczonego środowiska. Pusty `ROOT_PARTITION` w configu skasowałby więc realne urządzenie ustalone przez `disk_execute_plan`: dracut nie dostałby `root=`, a `generate_fstab` wywołałoby `get_uuid ""` i zginęło w połowie pliku. Dla schematów auto i dual-boot te nazwy są przypisywane dopiero w `disk_execute_plan`, czyli DŁUGO po zapisie configu przez kreator — pozostawienie ich nieustawionymi jest właśnie tym, na czym opiera się przekazanie wartości przez env.
- **Stan wyboru w kreatorze przeżywa TUI_BACK**: `screen_disk_select` czyści na wejściu `ROOT_PARTITION`/`SWAP_PARTITION`/`ESP_PARTITION`/`SHRINK_*`. Bez tego powrót i wybór innego dysku zostawiał starą wartość: `disk_plan_dualboot` pomijał tworzenie partycji i formatował STARĄ (z pominięciem bramki `ERASE`, która istnieje tylko na ścieżce „use existing"), a `disk_plan_shrink` podawał numer partycji z jednego dysku do `sfdisk -N` na drugim. Niezależnie od czyszczenia `lib/disk.sh` odrzuca teraz wartości spoza `TARGET_DISK` (`_partition_to_disk` + `die`).
- **`mount` pyta udev, co jest na partycji** (util-linux 2.42): zaraz po `mkfs` na partycji, którą udev znał jako pustą, kończył się "wrong fs type",
  12 razy na 12 na nośniku NixOS (02.01.2027, ext4 i xfs). Dlatego `disk_execute_plan` kończy się `udevadm settle`.
- **„0 zajęte" ≠ „nie udało się odczytać"**: `disk_get_partition_used_mib` zwraca niezerowy kod, gdy nie potrafi ustalić zajętości. Podłoga kreatora shrinku to `used + 1 GiB`, więc echo 0 przy nieczytelnym NTFS-ie (Fast Startup) cicho autoryzowało zjazd do 1 GiB.
- **Wolne miejsce: liczy się NAJWIĘKSZA luka, nie suma** — `disk_get_largest_free_mib`. `sfdisk --append` umieszcza partycję w JEDNEJ luce i rozciąga do następnej używanej, więc suma 15 GiB + 10 GiB przechodziła próg 20 GiB i dawała root 15 GiB.
- **Partycje z poprzedniej instalacji blokują `sfdisk`**: `cleanup_target_disk()` odmontowuje wszystkie partycje i deaktywuje swap przed `disk_execute_plan()`.
- **`eselect locale` format `utf8` nie `UTF-8`**: `eselect locale set "pl_PL.UTF-8"` → "target doesn't appear to be valid". Wymaga `pl_PL.utf8`. Rozwiązanie: `${locale/UTF-8/utf8}` w `system_set_locale()`.
- **Non-English locale + `myspell-en`**: L10N bez regionalnego wariantu angielskiego (np. `L10N="pl-PL en"`) powoduje REQUIRED_USE failure dla `myspell-en`. Zawsze dodawać `en-US` jako fallback w L10N.
- **`locale-gen` musi się zakończyć przed `eselect locale list`**: Jeśli nie dokończy (np. orphan tee), `eselect locale list` pokaże tylko `C`/`C.UTF-8`/`POSIX`. Ręczna naprawa: `echo "pl_PL.UTF-8 UTF-8" > /etc/locale.gen && locale-gen`.
- **Zabicie `tee` może kaskadowo ubić bieżącą komendę**: Gdy `try()` używa `| tee`, zabicie `tee` → broken pipe → SIGPIPE do komendy (np. genkernel). NIE zabijać tee podczas trwającej kompilacji — poczekać aż się zawiesi (brak aktywności w `top`).
- **`genkernel` przy retry buduje od nowa**: `genkernel all` robi `make mrproper` na początku — retry po padnięciu = pełna rekompilacja (20-60 min). Normalne zachowanie.
- **Exit code `0` przy faktycznym błędzie w `try()`**: Po `if cmd; then ...; fi` bez `else`, bash ustawia `$?` na 0 niezależnie od exit code komendy. `try()` wyświetla "Failed (exit 0)" mimo błędu. Bug kosmetyczny — detekcja błędu działa.
- **Hasła/hashe NIGDY w argumentach komend**: `openssl passwd -6 "${password}"` i `usermod -p "${hash}"` widoczne w `ps aux`. Używać: `openssl passwd -6 -stdin <<< "${password}"` i `_set_password_hash` (`lib/system.sh`), która podaje hash przez środowisko. Argument pozycyjny nie wystarcza: widzi go `ps`, a `try()` zapisuje całe polecenie do `/var/log/gentoo-installer.log`. Log i eksportowany preset mają prawa 0600.
- **`eval` na zewnętrznych danych**: Nie `eval "${line}"` na output `blkid` / plików konfig. Złośliwy label partycji może zawierać kod. Parsować przez `case`/`read` lub `declare`.
- **Hostname validation**: Hostname trafia do `/etc/conf.d/hostname` (source'owany przez OpenRC) i `/etc/hosts`. Walidować regex RFC 1123: `^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`.
- **`eval echo "~${user}"` → injection**: Zamiast tego `getent passwd "${user}" | cut -d: -f6`.
- **`try_resume_from_disk()` zwraca 0/1/2/3, nie boolean**: Nie używać `if try_resume_from_disk` — zawsze `rc=0; try_resume_from_disk || rc=$?; case ${rc}`.
- **DNS na Live ISO**: Live ISO może nie mieć skonfigurowanego DNS. `ensure_dns()` wpisuje `8.8.8.8` i `1.1.1.1`, gdy nazwy się nie rozwiązują, a sieć działa. Nie pyta pingiem (wiele sieci go odrzuca) i nigdy nie kończy instalatora: o braku sieci mówi `has_network`.
- **Motyw dialog**: `data/dialogrc` ładowany przez `export DIALOGRC=` w `init_dialog()`. Whiptail ignoruje DIALOGRC. Gum używa `GUM_*` env vars.
- **NIGDY `source /etc/profile` w instalatorze**: Skrypty `/etc/profile.d/` mogą odwoływać się do niezdefiniowanych zmiennych — `set -u` zabija skrypt mimo `|| true` (błąd ekspansji zachodzi PRZED wykonaniem komendy). Ponadto resetuje PATH (gum znika) i LANG. Sam `env-update` wystarczy.
- **32-bitowe UEFI przy 64-bitowym procesorze** (tablety Atom, pierwsze Maki): `grub-install --target=x86_64-efi` kończy się tam sukcesem, a komputer nie startuje. `is_efi_32bit` odmawia na pierwszym ekranie i w `preflight_checks` (tędy idzie `--install`), także z `--force`.
- **grub-install od 2.16 nie dodaje wpisu UEFI, gdy widzi stary o tej samej ścieżce**, choćby wskazywał partycję, której już nie ma: po ponownej instalacji na tym samym komputerze system nie wstawał, a instalator meldował sukces. Wpis rozpoznaje się po PARTUUID partycji ESP, nigdy po nazwie (`_ensure_efi_entry`, `_verify_efi_entries`).
- **Dysk i numer partycji ESP podają `whole_disk_of` i `_esp_partition_number`**, nigdy własne wyrażenie na nazwę: takie pomijało eMMC i przy Secure Boot nie powstawał wpis dla shim, bez słowa (gentoo#11). Wpis shim sprawdza dopiero koniec fazy `secureboot` (`_verify_shim_entry`); jego brak trafia do ostatniego okna.
- **`stage3_extract` cleanup odmontowuje ESP**: Cleanup usuwał stare pliki przy retry, ale katalog `efi/` (mount point ESP) też był łapany przez `find`. Po ekstrakcji stage3 `grub-install --efi-directory=/efi` failował. Fix: cleanup pomija `efi`, ESP re-montowany po ekstrakcji; safety net w `_execute_chroot_phase()` re-montuje ESP przed chroot.
- **`STAGE3_FILE` unbound przy resume**: Gdy `stage3_download` checkpoint przetrwa ale faza pominięta, `STAGE3_FILE` nie ustawione. `stage3_verify()`/`stage3_extract()` używają `_find_stage3_file()` (szuka `stage3-amd64-*.tar.xz` na MOUNTPOINT).
- **`infer_config_from_partition`**: parsowanie make.conf single-line only (nie obsługuje backslash continuation). Układ btrfs z fstab zapisuje jako `@:/:@home:/home`.
- **O wszystko pyta `_gum_ask`** (`lib/dialog.sh`): na czas okna wyłącza zamianę Entera na znak nowej linii (`stty -icrnl`), bo Enter wciśnięty przed narysowaniem okna przesuwał wybór w dół (void#54). Stan terminala wraca po każdym wyjściu, przy Ctrl-C przez `restore_terminal` w pułapce wyjścia. Klawisz w głównej powłoce czyta tylko `_gum_read_key` w podpowłoce: `read -s` przerwane przez Ctrl-C przywraca stan bez echa już po tej pułapce.
- **Testy NIGDY nie wołają funkcji dyskowych z `DRY_RUN=0` na realnych nazwach urządzeń.** `cleanup_target_disk` robi `umount -l` na wszystkim, co w `/proc/mounts` pasuje do `^<disk>[p]?[0-9]`, a `disk_execute_plan` odpala zakolejkowany plan — więc test wołający je z `TARGET_DISK=/dev/sda` jest bezpieczny wyłącznie dopóki testowany strażnik działa. Zdarzyło się to w tym repo **dwa razy**: raz poleciał realny `sfdisk` na dysku dewelopera, raz `umount -l /mnt/hdd` (oba przeżyły tylko dlatego, że testy nie biegną jako root, a błąd połyka `2>/dev/null || true`). Reguła: nazwa urządzenia w teście musi być niemożliwa (`/dev/zz-nonexistent-test`), a w `PATH` mają stać logujące atrapy `umount`/`swapoff` z asercją, że **nie zostały wywołane**.
- **Podstawienie po LEWEJ stronie `||` ma wyłączony `errexit` — i przy `inherit_errexit` rozbraja całą podpowłokę.** `result=$(...) || result="DIED"` wygląda jak przechwycenie awarii, a w rzeczywistości sprawia, że kod w środku podstawienia przestaje przerywać na błędzie: test przechodzi tak samo dla kodu poprawnego i zepsutego. Tak samo `$( ... )` bez `shopt -s inherit_errexit` w skrypcie testowym — podpowłoka podstawienia NIE ma `errexit`, choć produkcja (`install.sh`) ma. Przepis: `set +e; result=$( set -e; shopt -s inherit_errexit; … ); rc=$?; set -e` i osobne sprawdzenie `rc`.
- **`[[ -n "$x" ]] && cmd` pod `set -e` + `inherit_errexit` w funkcjach**: Gdy `x` puste, `[[ -n "" ]]` zwraca exit 1, `&&` short-circuituje, funkcja exituje z rc=1 → `set -e` zabija test. Użyć pełnego `if [[ -n "$x" ]]; then ...; fi`. (Łapał się w test_umpc.sh przy opcjonalnym board_name.)

## Debugowanie podczas instalacji na żywym sprzęcie

Gentoo Live ISO daje dostęp do wielu TTY (`Ctrl+Alt+F1`..`F6`). TTY1 = installer, TTY2-6 = wolne konsole. SSH na Live ISO można skonfigurować ręcznie — szczegóły w README.

### Multi-boot safety

**Kontenery, których nie da się sprawdzić, też liczą się jako system.** `crypto_LUKS` i `LVM2_member` nie są otwierane (nie pytamy o hasło ani nie aktywujemy VG) — sam fakt istnienia wystarcza, żeby pojawiła się opcja dual-boot i uzbroiła bramka `ERASE`. Bez tego zaszyfrowana Fedora/Ubuntu (instalacja domyślna!) była **niewidoczna**: kreator pokazywał wyłącznie „auto (DESTROYS ALL DATA)", a podsumowanie mówiło „brak wykrytych systemów". Skanowane są też `ext2`/`ext3`/`f2fs`.

**Fallback po katalogach w `EFI/`.** Windows miał go od zawsze (`EFI/Microsoft/Boot`), Linux nie miał żadnego. Teraz każdy katalog w `EFI/` inny niż `Boot`/`Microsoft`/`gentoo` ustawia `LINUX_EFI_LOADERS` → `LINUX_DETECTED=1`. Uwaga na kolejność: `detect_esp` biegnie PRZED `detect_installed_oses`, które zeruje `LINUX_DETECTED`, więc wynik jest doklejany na końcu tej drugiej funkcji.

**Nośnik, z którego wystartował instalator (`LIVE_MEDIUM_DISK`), jest zablokowany jako cel.** Powód: `cleanup_target_disk` robi `umount -l` na wszystkim z tego dysku — czyli wyciąga instalatorowi spod nóg własny squashfs — a `sfdisk` zaraz potem nadpisuje tablicę. Nie ma z czego zrobić `--resume`. Trzy rzeczy, które muszą tu zostać:

1. **`ensure_live_medium_detected` wołane poza kreatorem.** `detect_all_hardware` biegnie WYŁĄCZNIE z `tui/hw_detect.sh`, więc `--install --config` i `--resume` nigdy go nie uruchamiają. Bez tego wywołania w `cleanup_target_disk` i `validate_config` cała blokada była martwym kodem dokładnie na tych ścieżkach. Zmienna celowo NIE jest w `CONFIG_VARS` — nazwy urządzeń zmieniają się między bootami, więc zapisana odpowiedź byłaby gorsza niż żadna.
2. **`findmnt --nofsroot`.** Bez tego dla subwoluminu btrfs wychodzi `/dev/nvme0n1p3[/@]`, co przechodzi test `/dev/*`, a potem każde `lsblk` pada z „not a block device" — czyli funkcja jest no-opem na układzie, który ten instalator sam domyślnie tworzy.
3. **`_walk_up_to_disk` idzie w górę aż do `TYPE=disk`.** Jeden skok `PKNAME` nie wystarcza: Ventoy i ISO mapowane przez device-mappera wstawiają warstwę pośrednią, więc wynik byłby partycją albo węzłem dm, który nigdy nie zrówna się z wpisem w `AVAILABLE_DISKS`.

Blokada jest w czterech warstwach: opis `[INSTALL MEDIUM — DO NOT SELECT]` na liście, pętla (nie `TUI_BACK`!) w `screen_disk_select`, błąd w `validate_config` i `die` w `cleanup_target_disk`. **Furtka jest konieczna, nie opcjonalna:** ISO skopiowane na dysk wewnętrzny i bootowane przez GRUB loopback czyni ten dysk jednocześnie „nośnikiem" i jedynym sensownym celem — bez furtki pętla wyboru nie miałaby wyjścia. Trzy warunki, które muszą zostać:

- **`LIVE_MEDIUM_OVERRIDE_DISK` trzyma NAZWĘ DYSKU, nigdy gołego `yes`, i NIE jest w `CONFIG_VARS`.** Wartość `yes` zapisana przez `config_save` trafiłaby przez `preset_export` do przenośnej części presetu (nie ma jej w `PRESET_HW_VARS`) i na innej maszynie przepuściłaby jej pendrive'a — czyli dokładnie ta utrata danych, przed którą strażnik broni, przywrócona przez plik konfiguracyjny.
- **Warunek to `${#AVAILABLE_DISKS[@]} -le 1` ORAZ transport inny niż `usb`.** Liczenie komórek dialogu (`-le 2`) zaszywało założenie „dwie komórki na dysk", a niewykryty dysk wewnętrzny (Intel RST, brak sterownika) też zostawia pendrive'a jako jedyny wpis — wtedy okno namawiałoby operatora na skasowanie własnego nośnika instalacyjnego.
- **Ostrzeżenie o braku `toram`.** Po `sfdisk` `copy_installer_to_chroot` wciąż czyta instalator i config **z dysku**, więc bez nośnika w RAM-ie przebieg nie tyle „nie da się wznowić", co **przerwie się w połowie z już przepartycjonowanym dyskiem**. Kreator sprawdza `/proc/cmdline` i mówi to wprost.

Zejście z dual-boota na `auto` (brak ESP w maszynie) ma **własne** potwierdzenie zniszczenia danych — bramka z gałęzi `auto)` nigdy się tam nie wykonuje, bo ustawienie `PARTITION_SCHEME="auto"` następuje wewnątrz gałęzi `dual-boot)`. `detect_esp` pomija też ESP leżący na tym nośniku — inaczej katalogi z EFI pendrive'a raportowałyby Linuksa na czystej maszynie docelowej.

**`lsblk -dn -P` (key="value"), nie parsowanie pozycyjne.** Sama zmiana kolejności kolumn nie wystarczy: urządzenie z PUSTYM `TRAN` i niepustym `MODEL` (czytniki SD/MMC, md, dm, virtio) i tak przesuwa model do pola transportu — `mmcblk0 29.1G  SC32G` parsuje się jako `tran=SC32G`. Wartości wyciągane `sed`em, **nigdy `eval`em**: model to dane z urządzenia, a `MODEL="$(...)"` wykonałoby się (reguła o `eval` niżej).

**Fallback po `EFI/` ma wykluczenia (`_efi_dir_is_linux_loader`).** Każdy ESP OEM-owy nosi `EFI/Dell`, `EFI/HP`, `EFI/tools`, `EFI/Recovery` — bez listy wykluczeń Windows-only Dell dostawał „Dual-boot with Windows + Linux" i podsumowanie z nieistniejącym systemem.

**Po pełnym wipe (`_disk_clear_pre_wipe_detection`) czyszczone jest też `LINUX_EFI_LOADERS`.** Fallback po ESP ustawia `LINUX_DETECTED` NIE zapisując żadnej partycji, więc bramkowanie czyszczenia na `DETECTED_OSES_SERIALIZED` zostawiało flagę zapaloną po skasowaniu dysku — a `lib/bootloader.sh` emergował potem `os-prober` dla systemu, którego już nie ma.

**`_verify_grub_config` pomija kontenery LUKS/LVM.** `os-prober` nie zajrzy do nieotwartego kontenera, więc nie trafi on do `grub.cfg` — weryfikacja dawała trwałe, straszące ostrzeżenie „OS missing from GRUB" na koniec KAŻDEJ udanej instalacji na zaszyfrowanej maszynie.

Instalator wykrywa zainstalowane OS-y (Windows, Linux) skanując partycje. Wyniki w `DETECTED_OSES[]` (assoc array), serializowane do `DETECTED_OSES_SERIALIZED`. Zabezpieczenia:
- Dual-boot oferowany gdy wykryto Windows LUB innego Linuksa
- Partycje w menu pokazują: rozmiar, fstype, label, [nazwa OS]
- Wybór partycji z OS-em wymaga wpisania `ERASE`
- Summary w trybie dual-boot wymaga `YES` i pokazuje co przetrwa
- GRUB: os-prober mountuje inne OS-y, weryfikacja grub.cfg, weryfikacja wpisów EFI
- `efibootmgr` sprawdza czy wpisy Windows/Gentoo przetrwały

## Jak dodawać nowy ekran TUI

1. Utwórz `tui/nowy_ekran.sh` z funkcją `screen_nowy_ekran()`
2. Dodaj `source "${TUI_DIR}/nowy_ekran.sh"` w `install.sh`
3. Dodaj `screen_nowy_ekran` do `register_wizard_screens` w `run_configuration_wizard()`
4. Ekran musi zwracać `TUI_NEXT`/`TUI_BACK`/`TUI_ABORT`

## Jak dodawać nową zmienną konfiguracyjną

1. Dodaj nazwę do `CONFIG_VARS[]` w `lib/constants.sh`
2. Ustaw wartość w odpowiednim ekranie TUI + `export`
3. Użyj w odpowiednim module `lib/`

## Jak dodawać nową fazę instalacji

1. Dodaj checkpoint name do `CHECKPOINTS[]` w `lib/constants.sh`
2. Dodaj logikę w `_do_chroot_phases()` w `install.sh` (chroot) albo w `_execute_phase()` w `tui/progress.sh` (przed chrootem)
3. Dodaj entry w `INSTALL_PHASES[]` w `tui/progress.sh`
4. Opatrz blok `if ! checkpoint_reached "nazwa"; then ... checkpoint_set "nazwa"; fi`
