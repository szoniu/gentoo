# Próby w maszynie wirtualnej

Testy z `tests/` nie ruszają dysku. Te tutaj robią to naprawdę, w QEMU na plikach z `$VM_DIR`, nigdy na dyskach komputera.

## Cała instalacja jednym poleceniem

```bash
bash tests/e2e/full.sh openrc-ext4
```

Od pustego dysku: oficjalny minimalny nośnik, `install.sh --install` z presetem, zimny start z dysku, logowanie hasłem użytkownika i roota, `check.sh` od środka, wyłączenie. Obok celu leży cudzy dysk, który na końcu ma być bajt w bajt ten sam. Kod 0 znaczy, że przeszło wszystko; przy niepowodzeniu ostatnia linia mówi, na czym stanęło, a maszyna zostaje włączona do obejrzenia.

| Preset | Co sprawdza | Ile trwa |
|---|---|---|
| `openrc-ext4` | OpenRC, `dist-kernel`, ext4 | 50 min, każde `--resume` 1-12 min |
| `genkernel-xfs` | systemd, `genkernel`, xfs | |
| `systemd-btrfs` | systemd, `dist-kernel`, btrfs (domyślny układ kreatora) | |
| `plasma-openrc` | Plasma na OpenRC, btrfs, logowanie na ekranie SDDM; z `DISK_GB=70 INSTALL_LIMIT=43200` | |

Własny preset podaje się ścieżką. Dysk, hasła i ich hashe dokłada skrypt.

### Odcięty prąd i `--resume`

```bash
bash tests/e2e/full.sh openrc-ext4 --cut '>>> Installing .*gentoo-kernel-bin@3' --cut 'Phase: Networking@60'
```

Gdy wzorzec pojawi się w wyjściu instalatora (`@3`: trzy sekundy później), skrypt zatrzymuje maszynę na chwilę i kopiuje dyski: to dokładnie to, co zostałoby po odcięciu prądu. Instalacja idzie dalej, a po niej każda kopia przechodzi `--resume` z dyskami zamienionymi miejscami, start i kontrolę. Jedna instalacja wystarcza więc na kilka przerwań. Że niczego nie sformatowano, widać po niezmienionych UUID.

`--steps start` i `--steps resume` powtarzają tylko te kroki na tym, co zostało po poprzednim przebiegu.

### Ustawienia

| Zmienna | Znaczenie | Domyślnie |
|---|---|---|
| `VM_DIR` | dyski, nośnik, hasła i wyniki (`<preset>.log`, `.install.txt`, `.check.txt`, `.png`) | `~/vm/gentoo` |
| `VM_NAME`, `SSH_PORT` | nazwa kontenera albo usługi i port na 127.0.0.1; przy drugiej maszynie obok muszą być inne | `vm-gentoo`, 2264 |
| `INSTALLER_DIR` | instalator z innego worktree, np. z poprawką | to repo |
| `DISK_GB` | dysk nowego systemu | 40 |
| `INSTALL_LIMIT` | limit czasu instalacji w sekundach | 14400 |
| `MAX_LOAD`, `WAIT_LIMIT` | przy większym obciążeniu (średnia z 5 minut) maszyna nie startuje; tyle sekund czeka | liczba rdzeni, 3600 |

Bez systemd na komputerze QEMU działa w kontenerze: raz `bash tests/e2e/vm.sh image`. Maszyna bierze 4 rdzenie i 6 GB.

## Pozostałe

- `atoms.sh`: czy każdy pakiet z instalatora istnieje i nie jest zamaskowany. Sieć, parę sekund, bez maszyny.
- `accounts.sh`: konto i hashe po odciętym prądzie (Docker).
- `look.sh`, `os-prober.sh`: uruchamiane jako root **w** maszynie, bez dodatkowych dysków. Nośnik daje `vm.sh live <dysk>`, a instalator `vm.sh upload`.

## Pułapki

- Błąd polecenia w instalatorze skrypt ponawia dwa razy, jak człowiek, i zapisuje to w logu jako „tried again”. Zdarza się przy `emerge --sync`, gdy trafi na zepsuty serwer lustrzany.
- Dysk z genkernelem ma sterowniki z `defconfig`, więc system z maszyny nie mówi nic o sprzęcie. Mówi, czy jądro widzi roota, swap i usługi.
