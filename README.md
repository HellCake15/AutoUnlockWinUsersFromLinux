# AutoUnlockWinUsersFromLinux — Windows Password Reset Tool for Linux (C# `chntpw` Wrapper)

[🇬🇧 English](#-english-version) | [🇷🇺 Русский](#-русская-версия)

---

## 🇬🇧 English Version

A **C# (.NET)** CLI utility for Linux that finds an installed Windows OS across your drives and clears the password of **any local account — administrator or standard user** — using `chntpw`.

### Why I Made This Project

When resetting a forgotten Windows password from a Linux Live USB or a dual-boot machine, you usually have to find the right partition via `lsblk`, deal with NTFS mounting (including Windows Fast Startup / hibernation leftovers), locate the case-sensitive path to the `SAM` registry hive, and click through the `chntpw` prompts — which often mangle non-ASCII names such as `Администратор`.

This tool does the whole job in one run:

1. Lists every NTFS partition that is **not currently mounted** (`lsblk -rpn -o PATH,FSTYPE,MOUNTPOINT`).
2. Mounts each one **read-only** with `ntfs-3g`, without touching the file system, and looks for the `Windows`, `Users` and `Windows/System32/config` folders (case-insensitive).
3. Mounts the found Windows partition **read-write**. It does **not** run `ntfsfix` automatically; nothing on the volume is modified during the scan.
4. Prints every local account from the `SAM` hive with its role (`ADMIN` / `STANDARD USER`) and state (`active` / `disabled/locked`).
5. Clears the password of the account you pick, using its hexadecimal **RID** (`-u 0xRID`). This is exactly why standard users work just as well as administrators: `chntpw` writes to the account entry itself, no admin rights inside Windows are involved.
6. Syncs and unmounts the partition in all cases — including errors and Ctrl+C.

### What It Uses

* **C# / .NET 10** — process execution with `ProcessStartInfo.ArgumentList` (no shell quoting problems with paths or non-ASCII names), stream redirection and user-table parsing.
* **`lsblk`, `mount`, `umount`** (util-linux) — device discovery and mounting.
* **`ntfs-3g`** — NTFS read-only and read-write mounting.
* **`chntpw`** — listing users and editing the `SAM` hive.

No package manager is called at startup any more. The program only checks that these tools exist and prints the exact install command for **your** distribution (`apt`, `dnf`, `zypper`, `pacman` or `apk`). `lsblk` is used when present; without it the partitions are found through `/sys/block`, so a minimal system works too.

### Hibernation / Fast Startup

If Windows was shut down with Fast Startup or is hibernated, the volume is left "dirty". Depending on the `ntfs-3g` version this means either an error, a silent read-only mount, or a mount that looks fine but cannot save the SAM hive. The program therefore **verifies the mount is writable** after mounting and, if it is not, explains the situation and offers a retry with:

```
ntfs-3g -o rw,remove_hiberfile
```

(confirmation required) or `skip` to try anyway. `remove_hiberfile` deletes `hiberfil.sys` and permanently discards the suspended Windows session. Type `yes` only if you don't need whatever was open in Windows. Afterwards the partition is mounted read-write and the password reset works normally.

### Building the HellCake15 live ISO

Everything image-specific is in `tool/`; see **`tool/HOWTO-DEBIAN.md`** for the full guide.

* `tool/build-live-iso.sh` — **rootless** builder that remasters Debian 13.8.0's official console-only live image (kernel 6.12, BIOS + UEFI) into `dist/HellCake15-Live-13.8.0-amd64.iso`. No `sudo`, no `live-build`, no `debootstrap`.
* `tool/live-overlay/` — HellCake15 console branding: figlet menu (`hellcake15`), cyan `HellCake15@live` prompt, `/etc/issue` + `/etc/motd`, `help-live`, root autologin on tty1/ttyS0, and the shell fallback `winpass-unlock`.
* `tool/live-overlay-iso/` — branded isolinux/GRUB menus with three entries (normal, **NVIDIA-safe `nomodeset`**, serial console), a custom GRUB theme and splash.
* `tool/tools/fetch-debs.py`, `register-debs.py` — download and register `chntpw`, `ntfs-3g`, `fuse3` inside the image so `dpkg -l` is consistent.

```bash
sudo apt-get install curl libarchive-tools squashfs-tools xorriso python3
./tool/build-live-iso.sh            # -> dist/HellCake15-Live-13.8.0-amd64.iso
```

The image is **console-only**, logs in as `root` automatically and starts the HellCake15 menu. It ships the self-contained C# tool (`hellcake15-winunlock`), `chntpw`, `ntfs-3g` and `fuse3`, and includes Debian's NVIDIA firmware. Secure Boot normally keeps working, because Debian's signed `shim`/GRUB inside `efi.img` are left untouched.

Important difference: on a hibernated volume the **shell fallback only lists the accounts** and changes nothing. It never deletes `hiberfil.sys`, because that would destroy unsaved work of the suspended Windows session without asking. The C# tool, which asks explicitly, is the one that can clear the hibernation flag.

### Usage

```bash
sudo ./chntpw
```

Sudo is used automatically when the program is not started as root. The mount point is a temporary directory (`/tmp/win-sam-<random>`), created and removed by the program, so an existing mount on `/mnt` or `/media` is never touched. Partitions that are already mounted are skipped — unmount the Windows volume in your file manager first.

### Limitations

* **Local accounts only** — passwords stored in `SAM`. Microsoft (online) account passwords are not stored there and cannot be reset this way.
* **Linux tools are not bundled.** `chntpw` and `ntfs-3g` are C programs and system-level mount helpers; they stay system packages and must be installed (the program prints the command). There are no NuGet packages that can replace them.
* A password is **cleared**, not revealed: the result is an empty password. BitLocker-encrypted volumes need to be unlocked before use.

---

## 🇷🇺 Русская версия

Консольная утилита на **C# (.NET)** для Linux, которая находит установленную Windows и сбрасывает пароль **любой локальной учётной записи — и администратора, и обычного пользователя** — через `chntpw`.

### Для чего сделан проект

Чтобы сбросить забытый пароль Windows с Live-флешки или из второй системы Linux, обычно приходится искать раздел через `lsblk`, разбираться с монтированием NTFS (включая остатки от "Быстрого запуска" и гибернации), искать путь к файлу реестра `SAM` и вручную проходить меню `chntpw`, где русские имена вроде `Администратор` превращаются в нечитаемые символы.

Программа делает всё за один запуск:

1. Находит все NTFS-разделы, которые **сейчас не смонтированы** (`lsblk -rpn -o PATH,FSTYPE,MOUNTPOINT`).
2. Монтирует каждый **только для чтения** через `ntfs-3g`, ничего не меняя на диске, и ищет папки `Windows`, `Users` и `Windows/System32/config` без учёта регистра.
3. Монтирует найденный раздел с Windows **на запись**. `ntfsfix` при старте больше не вызывается.
4. Показывает всех локальных пользователей из реестра `SAM` с ролью (`ADMIN` / `STANDARD USER`) и состоянием (`active` / `disabled/locked`).
5. Сбрасывает пароль выбранной учётной записи по её **RID** (`-u 0xRID`). Именно поэтому обычные пользователи работают так же, как администраторы: `chntpw` правит саму запись пользователя в `SAM`, права администратора внутри Windows здесь не нужны.
6. В любом случае — включая ошибки и Ctrl+C — синхронизирует и размонтирует раздел.

### Что используется

* **C# / .NET 10** — запуск процессов через `ProcessStartInfo.ArgumentList` (проблем с кавычками, пробелами и кириллицей в путях нет), перенаправление потоков и разбор таблицы пользователей.
* **`lsblk`, `mount`, `umount`** (util-linux) — поиск устройств и монтирование.
* **`ntfs-3g`** — монтирование NTFS для чтения и записи.
* **`chntpw`** — список пользователей и редактирование файла `SAM`.

Пакетный менеджер при запуске больше не вызывается. Программа лишь проверяет наличие утилит и печатает точную команду установки для **вашего** дистрибутива (`apt`, `dnf`, `zypper`, `pacman` или `apk`). `lsblk` используется при наличии; если его нет, разделы находятся через `/sys/block`, поэтому минимальная система тоже подходит.

### Гибернация и «Быстрый запуск»

Если Windows была выключена с «Быстрым запуском» или находится в гибернации, том остаётся «грязным». В зависимости от версии `ntfs-3g` это даёт ошибку, молчаливое монтирование только для чтения или монтирование, которое выглядит рабочим, но сохранить `SAM` не даёт. Поэтому программа **проверяет запись** после монтирования и, если том только для чтения, объясняет причину и предлагает повтор с параметром:

```
ntfs-3g -o rw,remove_hiberfile
```

(с подтверждением) либо `skip`, чтобы попробовать без него. `remove_hiberfile` удаляет `hiberfil.sys` и безвозвратно сбрасывает приостановленный сеанс Windows. Пишите `yes`, только если открытые в Windows программы и файлы вам не нужны. После этого раздел монтируется на запись, и сброс пароля проходит штатно.

### Сборка Live-образа HellCake15

Всё, что относится к образу, лежит в `tool/`; полная инструкция — **`tool/HOWTO-DEBIAN.md`**.

* `tool/build-live-iso.sh` — **сборка без root**: пересобирает официальный консольный Live-образ Debian 13.8.0 (ядро 6.12, BIOS + UEFI) в `dist/HellCake15-Live-13.8.0-amd64.iso`. Не нужны `sudo`, `live-build` и `debootstrap`.
* `tool/live-overlay/` — оформление консоли HellCake15: figlet-меню (`hellcake15`), циановое приглашение `HellCake15@live`, `/etc/issue` + `/etc/motd`, `help-live`, автологин root на tty1/ttyS0 и shell-версия `winpass-unlock`.
* `tool/live-overlay-iso/` — брендированные меню isolinux/GRUB с тремя пунктами (обычный, **NVIDIA-safe `nomodeset`**, последовательная консоль), своя тема GRUB и заставка.
* `tool/tools/fetch-debs.py`, `register-debs.py` — скачивают и регистрируют `chntpw`, `ntfs-3g`, `fuse3` внутри образа, чтобы `dpkg -l` показывал их установленными.

```bash
sudo apt-get install curl libarchive-tools squashfs-tools xorriso python3
./tool/build-live-iso.sh            # -> dist/HellCake15-Live-13.8.0-amd64.iso
```

Образ **только консольный**: автоматически входит под `root` и запускает меню HellCake15. Внутри — самодостаточная C#-утилита (`hellcake15-winunlock`), `chntpw`, `ntfs-3g`, `fuse3` и фирменные прошивки NVIDIA из Debian. Secure Boot обычно продолжает работать, потому что подписанные `shim`/GRUB Debian внутри `efi.img` не изменяются.

Важное отличие: на «грязном» томе **shell-версия только показывает список учётных записей** и ничего не меняет. Она никогда не удаляет `hiberfil.sys`, потому что это без спроса уничтожило бы несохранённую работу приостановленной Windows. Снимать флаг гибернации (с явным подтверждением) умеет C#-программа.

### Запуск

```bash
sudo ./chntpw
```

Если программа запущена не от root, `sudo` вызывается автоматически. Точка монтирования — временный каталог (`/tmp/win-sam-<случайный>`), который программа сама создаёт и удаляет, поэтому уже смонтированное в `/mnt` или `/media` не затрагивается. Уже смонтированные разделы пропускаются — сначала размонтируйте диск с Windows в файловом менеджере.

### Ограничения

* **Только локальные учётные записи** из файла `SAM`. Пароли онлайн-аккаунтов Microsoft там не хранятся, и сбросить их таким способом нельзя.
* **Системные утилиты не встраиваются в проект.** `chntpw` и `ntfs-3g` — это программы на C и системные помощники монтирования; они остаются пакетами дистрибутива, и их нужно установить (команда выводится программой). NuGet-пакетов, которые их заменяют, нет.
* Пароль **сбрасывается**, а не восстанавливается: в итоге у учётной записи будет пустой пароль. Разделы с BitLocker нужно расшифровать заранее.
