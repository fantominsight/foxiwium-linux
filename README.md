# Foxiwium Linux

**Настоящий Linux**: Debian-based live-ISO с **KDE Plasma на X11** и
**графическим установщиком Calamares**. Собирается через `debootstrap`,
`initramfs-tools` + `live-boot` и `grub-mkrescue` (GRUB BIOS+UEFI).

## Быстрый старт

```bash
make iso-in-docker       # build/foxiwium-2.0-Garmr-amd64.iso (ВСЁ в Docker)
make run                 # запустить live в QEMU (окно)
make run-nographic       # запустить в QEMU (serial console)
make deepclean           # удалить build/, rootfs/ и rootfs-i386/

# 32-битная сборка (bookworm — в trixie нет i386-ядра):
./build-env/run-in-container.sh env ARCH=i386 SUITE=bookworm \
    bash scripts/create-iso.sh   # -> build/foxiwium-2.0-Garmr-i386.iso
```

**ПРЕДУПРЕЖДЕНИЕ**: скрипты сборки НИКОГДА не запускать на хосте — они
bind-mount'ят /dev,/sys,/proc внутрь `rootfs/`, и `rm -rf` может стереть
host `/dev` (уже случалось). Сборка — только в Docker: `make iso-in-docker`
(контейнер настраивается сам через `make docker-builder`).

## Графика

- **KDE Plasma 6 на X11** (Xorg), дисплейный менеджер **SDDM** (autologin в
  live-сессии). Wayland отключён намеренно.
- NVIDIA GeForce GT 210 (и аналоги) работает через открытый драйвер
  **nouveau** (конфиг: `rootfs-overlay/etc/X11/xorg.conf.d/20-foxiwium-video.conf`).
  Это режим по умолчанию.
- Проприетарный драйвер ставится по желанию утилитой **`foxiwium-nvidia`**:
  - `340.108` и `390.157` — офлайн, из `.run`-установщиков в `/opt/nvidia-drivers/`;
    к ним применяется поддерживаемый Debian бэкпорт-серия патчей для свежих ядер;
  - `470` / `latest` — через apt (`nvidia-tesla-470-driver`, `nvidia-driver`);
  - ветка подбирается автоматически по PCI-ID (`foxiwium-nvidia detect`),
    GT 210 → 340.108; откат на nouveau: `sudo foxiwium-nvidia remove`.
  Внимание: 340.xx рассчитан на старый Xorg — если после перезагрузки X не
  стартует, вернитесь на nouveau той же командой.

## Установка на компьютер / в VM

- В меню GRUB выбрать **"Foxiwium Linux — install to hard disk"** (или после
  загрузки live кликнуть иконку **"Install Foxiwium Linux"** на рабочем столе).
- Откроется графический мастер **Calamares**: язык → раскладка → разметка
  диска (erase / manual) → пользователь и пароль root → установка → GRUB
  (BIOS и UEFI, включая Secure Boot через shim-signed) → перезагрузка.
- Ручной chroot-допил после установки больше НЕ нужен: в rootfs предустановлены
  реальные `grub-pc` + `grub-efi-amd64-signed`/`shim-signed`, а DNS ведёт
  NetworkManager обычным файлом `/etc/resolv.conf` (systemd-resolved отключён).

## Репозиторий пакетов Fantominsight

Подключён из коробки (`rootfs-overlay/etc/apt/sources.list.d/fantominsight.list`,
ключ в `etc/apt/keyrings/`):

```
deb [signed-by=/etc/apt/keyrings/fantominsight.asc] https://apt.fantominsight.com stable main
```

Там лежат фирменные пакеты: `fi-ui`, `foxiwium-branding`, `foxiwium-kde-settings`,
`foxiwium-sddm-theme`, `foxiwium-wallpapers`, `foxiwium-grub-theme`, `fox-help`
и утилиты (btop, neofetch и пр.).

## Как это устроено

- `scripts/build-rootfs.sh` — debootstrap (amd64 → trixie, i386 → bookworm)
  в `rootfs/` или `rootfs-i386/`, установка пакетов (Plasma, SDDM, Xorg,
  nouveau, Calamares), initramfs с live-boot, оверлей и офлайн NVIDIA-пак.
- `scripts/fetch-nvidia.sh` — скачивает `.run`-установщики NVIDIA (340.108,
  390.157), серии бэкпорт-патчей ядра из исходников Debian и PCI-ID таблицы
  в `assets/nvidia/` (запускается один раз; результат коммитится).
- `rootfs-overlay/` — конфиги и брендинг гостя: sources.list, networkd,
  sshd, console, os-release, motd, fox-help, SDDM/X11, установщик
  (`etc/calamares/`), иконка установщика, polkit-правило.
- `scripts/create-iso.sh` — squashfs корневой ФС + GRUB ISO (`/live/vmlinuz`,
  `/live/initrd.img`, `/live/filesystem.squashfs`, загрузка с `boot=live`).
- `grub/grub.cfg` — меню (live, install, serial, verbose).
- `build-env/` — Docker-контейнер сборки + `run-in-container.sh`.

## Требования (хост)

Docker (для сборки), `qemu-system-x86_64` (для запуска). Сеть нужна для
debootstrap/apt внутри контейнера.

## Переменные окружения

- `ARCH=amd64|i386` — целевая архитектура (i386 требует `SUITE=bookworm`).
- `FORCE=1` — пересобрать rootfs заново.
- `SUITE=trixie` — suite Debian (по умолчанию зависит от ARCH).
- `MIRROR=...` — другой зеркальный сервер.
- `ROOT_PASSWORD=...` — пароли `root`/`fox`.
- `SQUASHFS_COMP=xz` — другой алгоритм сжатия squashfs.
