# Foxiwium OS — дорожная карта и состояние проекта

> **Примечание (2026-08):** проект переведён на настоящий Linux — Debian-based
> live-дистрибутив Foxiwium Linux (сборка в `scripts/`, конфиги в
> `rootfs-overlay/`, см. `README.md`). Этот файл ниже документирует **старое
> самописное ядро**, которое перенесено в `legacy-kernel/`.

Этот файл — единый источник правды между сессиями. Веди его при каждом крупном
изменении. Файл на русском, т.к. проект ведётся на русском.

**Пароль sudo/root/fox** - breadyouroute4

---

## 0. Текущее состояние (2026-08-21)

**Починка Calamares / DNS / репозиторий (сделано 2026-08-21):**
- **GRUB после установки ставится сам**: в rootfs теперь реальные пакеты
  `grub-pc` (BIOS) + `grub-efi-amd64-bin/-signed` + `shim-signed` (UEFI и
  Secure Boot; Debian-патченный grub-install сам берёт подписанный образ).
  Раньше стояли только `-bin`, поэтому Calamares не могла поставить загрузчик,
  и после установки приходилось вручную chroot+apt install grub-pc+
  grub-install. Правка: `scripts/build-rootfs.sh` (grub_packages) +
  `scripts/patch-rootfs.sh` (точечный апдейт готового rootfs без пересборки).
- **DNS больше не умирает после установки**: `systemd-resolved` отключён, а
  его висячий симлинк `/etc/resolv.conf → ../run/systemd/resolve/stub-resolv.conf`
  (причина «нет интернета» в установленной системе) заменён обычным файлом;
  NetworkManager ведёт resolv.conf сам
  (`rootfs-overlay/etc/NetworkManager/conf.d/90-dns.conf`, rc-manager=file).
  Ручной фикс «unlink + nameserver 8.8.8.8» больше не нужен.
- **UEFI-fallback**: в `bootloader.conf` добавлен `efiBootLoaderId: "debian"` —
  прекомпилированный grubx64.efi от Debian жёстко ждёт префикс /EFI/debian,
  иначе fallback даёт GRUB-shell (calamares wiki "Debian GRUB + EFI").
- **Репозиторий apt.fantominsight.com подключён из коробки** (live и
  установленная система): sources.list.d/fantominsight.list + ключ в
  keyrings (signed-by). Suite `stable`, компонент `main`; там fi-ui,
  foxiwium-branding/kde-settings/sddm-theme/wallpapers/grub-theme,
  fox-help, btop и пр. Проверено: `apt update` внутри rootfs проходит,
  кандидаты видны.
- Пересобран ISO из пропатченного rootfs (`build/foxiwium.iso`, ~1.9G),
  live-загрузка в QEMU проверена до login-промпта по serial.
- SSH-доступ к серверу 141.105.66.234: ключ ed25519 ("foxiwium") ещё НЕ
  установлен в authorized_keys — нужен разовый ssh-copy-id от владельца.

**E2E-тест установки (сделано 2026-08-21):** `scripts/test-install-build.sh`
(выполнять ТОЛЬКО в контейнере) воспроизводит шаги Calamares над реальным
squashfs из ISO: разметка → unpackfs → chroot grub-install → update-grub →
fstab. Результат: **BIOS (msdos, i386-pc) и UEFI (GPT, x86_64-efi с
shim+signed grub на ESP) обе установленные системы доходят до `foxiwium
login:` в QEMU/OVMF.** Нюансы контейнера: нет udev → узлы /dev/loopNpN не
создаются (обход: loop c --offset/--sizelimit по выводу parted; grub-install
с явным --modules), и grub-mkconfig пишет root=/dev/loopN (обход:
GRUB_DEVICE="UUID=..." в /etc/default/grub). В реальном Calamares этих
проблем нет — его mount.conf биндит /run/udev в target.

**Инцидент хоста 2026-08-21:** прерванный sudo-скрипт E2E унёс монтировки
/dev/pts, /dev/shm, cgroup2, securityfs → «no such device» у GUI и сломанный
Docker. Восстановлено вручную (mount devpts/tmpfs/cgroup2/securityfs +
restart apparmor/docker). Урок: любые loop/chroot операции — только в
контейнере (теперь так и есть).

**Осталось проверить:** полный сквозной install-тест через сам GUI Calamares в
QEMU (мастер → разметка → unpackfs → GRUB) на реальном клике.

---

## 0a. Состояние до 2026-08-21 (2026-08-15)

**Графический десктоп + установщик (сделано):**
- KDE Plasma 6 на **X11** (Xorg), дисплейный менеджер **SDDM**. Wayland
  отключён намеренно: целевая видеокарта NVIDIA GeForce GT 210 получает
  ускорение только на X11 через открытый драйвер nouveau (проприетарный
  nvidia-legacy для этой карты EOL и удалён из Debian).
- **Графический установщик Calamares** (как в Manjaro/Kali): загрузка live →
  пункт меню GRUB "install to hard disk" (или иконка на рабочем столе) →
  мастер (язык, раскладка, разметка диска, пользователь, GRUB BIOS+UEFI).
  Конфиг: `rootfs-overlay/etc/calamares/`, кастомные шаги —
  `foxiwium-finalize` (чистит live-пользователя fox и autologin),
  `foxiwium-bootloader-config` (os-prober).
- Автозапуск установщика работает через **sudo** (а не pkexec): в live
  pkexec виснет даже при разрешающем polkit-правиле, поэтому обёртка
  `calamares-install-foxiwium` запускает calamares как `sudo -E /usr/bin/calamares`
  (live-пользователь имеет passwordless sudo через
  `rootfs-overlay/etc/sudoers.d/foxiwium`, который `foxiwium-finalize` удаляет
  в установленной системе). Проверено: окно установщика открывается (1024x580),
  все модули/брендинг загружаются.
- Установщик работает на реальном ПК и в QEMU (BIOS и UEFI).

**В процессе (2026-08-15):** полный сквозной install-тест в QEMU (мастер →
разметка → unpackfs → GRUB) и загрузка установленного диска.

**Сборка ВСЕГДА в Docker** (`build-env/`, `make iso-in-docker`). Причина —
история из раздела 7: `rm -rf rootfs/` трижды стирал host `/dev` через
bind-mount. См. `scripts/WARNING.md`.

---

## 1. Как собрать, запустить и отладить

```bash
make iso-in-docker              # rootfs + ISO в Docker (рекомендуется)
make run                        # live-загрузка в QEMU (окно)
make run-install                # QEMU с установщиком (см. ниже)
```

- **Установка в QEMU:** `qemu-system-x86_64 -cdrom build/foxiwium.iso \
  -m 2048M -cpu max -accel kvm -nic user -display sdl -hda test-disk.img`
  (создай `qemu-img create -f raw test-disk.img 20G`), в меню GRUB выбрать
  "install to hard disk" → дождаться автозапуска Calamares.
- **Docker-контейнер:** `build-env/run-in-container.sh make iso`. Образ
  собирается через `make docker-builder` (Debian trixie + debootstrap +
  squashfs-tools + grub-mkrescue). Сеть `--network=host`, права `--privileged`
  (нужны bind-mount'ы /proc,/sys,/dev внутри rootfs).

---

## 2. Что работает сейчас

### Сеть (в QEMU через slirp NAT)
- RTL8139 PCI-драйвер: RX-кольцо 8192 байта, TX-буферы 4 шт.
- Стек: ARP, IPv4, ICMP echo (ping), UDP, DNS-резолвер, TCP (открытие/закрытие/
  приём/передача), HTTP/1.1 GET.
- Проверено в QEMU: `dns_resolve("example.com")` → IP; `http_get(...)` → 511
  байт HTML; браузер грузит `http://example.com/` (559 байт, `<!doctype`);
  терминал `curl` печатает тело (559 байт), `wget` сохраняет `index.html`,
  `ping example.com` / `ping 10.0.2.2` — реальный ICMP.

### Терминальные сетевые команды (больше НЕ заглушки)
- `ping <host|ip>` — резолвит имя через `net::dns_resolve()`, потом `net::ping`.
- `curl <url>` — `net::http_get()` + вывод тела в stdout оболочки.
- `wget <url>` — скачивает и сохраняет файл в текущую директорию VFS.

### Ключевой фикс RX-гонки (QEMU slirp)
QEMU доставляет пакеты асинхронно из своего главного цикла. Гостевой busy-wait
без выхода в QEMU крутится в чистом гостевом коде, и ответ никогда не приходит.
Поэтому в `rtl8139::receive()` (`kernel/drivers/rtl8139.cpp:218`):
- пакета нет → 4× `port::inl(io_base + REG_CMD)` (PIO-выход), вернуть -1;
- ROK есть → 8× PIO-выход перед копированием (пусть DMA докончится).

Регистры: REG_CMD=0x37, REG_CAPR=0x34, REG_RBSTART=0x30, REG_MAC0=0x00,
REG_RCR=0x44, REG_IMR=0x3C. RX: header[0] bit0 = ROK, header[1] = размер(+CRC),
CAPR пишется `rx_ptr - 0x10`.

---

## 3. Подтверждённые баги (по приоритету)

1. **ARP-truthy баг** (исправлен, `kernel/drivers/net.cpp http_dns_step`):
   `arp_lookup()` возвращает 1 (попадание) / −1 (промах), а `-1` — truthy в C,
   поэтому `if (arp_lookup(...))` был всегда истинен. Первый DNS-запрос уходил
   с пустым ARP-кэшем, `ip_send` его молча дропал, повторной отправки не было →
   `http_get=-3`. Фикс: `== 1`. Плюс `http_dns_step` теперь шлёт первый ARP
   сразу (флаг `dns_arp_started`), как старый `arp_resolve`.
2. **`parse_url` отклоняет `https://`** (`kernel/drivers/net.cpp:745`):
   `return -1` на схему https — «нет TLS». Пока TLS не сделан, остаётся так.
3. **`http_get` не следует редиректам 301/302** — из-за этого DuckDuckGo
   (`html.duckduckgo.com/html/?q=...`) недоступен по http: DDG принудительно
   отдаёт `301 → https`. Фикс: парсить заголовок `Location:` и повторять
   запрос (макс. ~5 переходов). Заголовки заканчиваются на `\r\n\r\n`
   (`find_header_end`, net.cpp:785).
4. **Нет кнопки WiFi** в панели. Кнопка питания нарисована в `draw_panel()`
   (`kernel/main.cpp:475`, клик на `main.cpp:1821`, x = `fw - 98`). Кнопку WiFi
   нужно добавить слева от неё (например x = `fw - 138`), с выпадающим списком
   сетей и индикатором подключения. Самих сетей нет (см. раздел 6).
5. **Нет TLS/HTTPS** — почти весь интернет недоступен (см. раздел 5). Поиск
   сделан в обход через Bing RSS (см. ниже).

---

## 4. Архитектура сетевого стека (для справки)

- `kernel/drivers/rtl8139.h/.cpp` — NIC. `receive()/send()`.
- `kernel/drivers/net.h/.cpp` — протоколы. Публичный API:
  `init, ready, poll, get_mac, get_ip, get_gateway, ip_to_str, parse_ip,
  ping(ip,max_iter), dns_resolve(host,&ip,max_iter),
  tcp_open/send/recv/peer_closed/close, http_begin(url,out,max_out) +
  http_poll(budget) + http_cancel (асинхронный HTTP),
  http_get(url,out,max_out,max_iter) — синхронная обёртка,
  get_tx_count, get_rx_count`.
- Коды ошибок HttpJob: −1 нет NIC, −2 плохой URL/scheme (https), −3 DNS fail,
  −4 TCP fail, −5 таймаут.
- Асинхронный HTTP: `http_begin` (фазы 1 DNS, 2 TCP, 3 приём), `http_poll(budget)`
  делает `budget` шагов за кадр; браузер зовёт `browser::update()` в main-loop
  (main.cpp:1580) после `net::poll()`.
- DNS-фикс: глобальный `dns_pending_id` (сравнение ID в `dns_handle`), и вызов
  `dns_handle(udp + 8, len - 8)` (начинается с DNS-заголовка, не с UDP).
- `poll_internal()` (net.cpp) разбирает пакеты; main-loop зовёт `net::poll()`
  (main.cpp ~1597). busy-wait-циклы внутри http_get/tcp/dns/arp зовут
  `poll_internal()` сами.
- Рейс QEMU slirp (async-доставка RX): `receive()` и `send()` делают PIO-выходы
  (чтение `REG_CMD`); после TX — 8 выходов, при пустом кольце — 8, при ROK — 16.
  Без них busy-poll спиннился в чистом guest-коде и ответ не приходил.
- Браузер `kernel/apps/browser.h`: асинхронный `load()` → `http_begin`,
  `update()` → `http_poll`; `navigate()` (browser.h:723) — поиск/URL/локальный
  файл; `show_error()` — «Error code: -N».

### Поиск в браузере (работает без TLS)

- Ввод в адресной строке, не похожий на URL (без `://`, без точки-без-пробелов)
  → поисковый запрос: `url_encode()` → `http://www.bing.com/search?q=…&format=rss`.
- Bing отдаёт RSS по чистому http (200, ~4 КБ, прямые ссылки без редиректов):
  `www.bing.com/search?q=test&format=rss` → `<item><title>…</title><link>URL</link>…`.
  Проверено: 10 результатов, 4081 байта, стабильно.
- DuckDuckGo НЕ годится: `html.duckduckgo.com` и `lite.duckduckgo.com`
  принудительно отдают `301 → https` (нужен TLS). Google по http — консент-стена,
  Mojeek — пустая JS-оболочка, Yandex — капча, Brave — https-редирект.
- `rss_to_html()` (browser.h) конвертирует RSS в `<a href=…>`; `update()` зовёт
  его для `s.current`, содержащего `format=rss`.
- Результаты ссылаются на `https://…` → клик даст «Unable to load −2» до TLS.

---

## 5. Дорожная карта (порядок утверждён пользователем)

1. **Интернет** (весь, а не только example.com):
   a. ✔ URL-баг починен (`url_is_http` + https, асинхронный HTTP);
   a2. ✔ **поиск в браузере** уже работает без TLS: адресная строка →
       Bing RSS (`www.bing.com/search?q=…&format=rss`), результаты — ссылки.
   b. редиректы 301/302 в `http_get` (нужны: DDG и почти все сайты
      отдают 301/302, включая http→https);
   c. **TLS/HTTPS** — самое ценное: почти весь интернет это HTTPS.
      План TLS: SHA-256 → AES-128-GCM (или AES-CBC+HMAC) → RSA/ECC → handshake
      TLS 1.2 (минимум) → проверка сертификатов (доверенное хранилище —
      отдельный вопрос). Долго, по этапам, но даёт максимум пользы.
   d. HTTP/2, JS/CSS-движок — когда-нибудь, за горизонтом.
2. **Работа с файлами** (VFS): расширить права, редактирование, копирование
   между разделами, сохранять вложения и т.п.
3. **Терминал**: доработка (Xandr).
4. **Настройки**: GUI-апплет настроек.
5. **TTY** (виртуальные консоли).
6. **Экраны ошибок**: Kernel Panic! синий/чёрный экран как в Linux.
7. **Звуки, текстуры** и прочий мультимедиа.

Порядок жёсткий: интернет → файлы → терминал → настройки → TTY → паника →
звук/текстуры.

---

## 6. План XHCI + USB WiFi (выбранное направление)

Цель: реальное железо + USB WiFi + подключение к роутеру. Выбран вариант
«USB XHCI стек + WiFi» (не TLS, не e1000 — решение пользователя).

Сейчас в ядре НЕТ USB вообще: ни XHCI/EHCI, ни классов устройств. Путь:

### Фаза A — XHCI-контроллер (в QEMU)
- PCI-скан по класс-коду `0x0C0330` (QEMU: `qemu-xhci` = 1B36:000D,
  `nec-usb-xhci` = 1033:0194). Сейчас PCI-скан только шины 0 (как у RTL8139).
- BAR0 — 64-битный MMIO BAR (BAR0+BAR1). Включить mem+bus master
  (PCI cmd 0x04 |= 0x6). Замапить через `vmm::map_page()` на
  `0xFFFF800001000000` (в стороне от кучи на 0xFFFF800040000000).
- Капы: CAPLENGTH(0x00), HCSPARAMS1(0x04: MaxSlots[0:7], MaxIntrs[8:15],
  MaxPorts[24:31]), HCCPARAMS1(0x10: CSZ=bit0, 64-bit=bit2), RTSOFF(0x18),
  DBOFF(0x14).
- Операционные: USBCMD(0x00: RS=0, HCRST=1, INTE=2), USBSTS(0x04: HCH=0,
  CNR=8), CRCR(0x10, 64-bit), DCBAAP(0x18, 64-bit), CONFIG(0x20).
- Сброс: USBCMD.HCRST=1, ждать самоочистки и USBSTS.CNR=0, HCH=1.
- Кольца (каждое — страница pmm::alloc_page()):
  - command ring 256 TRB × 16 байт; CRCR = PTR | RCS(1). В QEMU одинарный
    сегмент заворачивается вручную (toggle cycle) — без Link TRB; на реальном
    железе нужен Link TRB.
  - event ring 256 TRB; ERST = 1 сегмент (ERSTBA 64-bit + ERSTSZ=1) на
    ручтиме: Interrupter[0] на RTSOFF+0x20: ERSTSZ(0x08), ERSTBA(0x10),
    ERDP(0x18). Начальный cycle=1.
  - DCBAAP: массив MaxSlots+1 × 8 байт (страница).
- Запуск: CONFIG = MaxSlots, USBCMD.RS=1, ждать сброса HCH.
- Порта: PORTSC при op+0x400+(n-1)*0x10. PP(8)=питание, PR(4)=reset, ждать
  PRC(9), скорость Speed[20:23] (1=FS,2=LS,3=HS,4=SS), CCS(0).
- Команды через command ring + Doorbell[0]=0 (DBOFF):
  - Enable Slot (TRB type 0) → event вернёт Slot ID (code 1 = Success);
  - Set Address (TRB type 3): input context = ICC(2 DWORD, Add=1<<8) + Slot
    Context; размер контекста: CSZ ? 64 : 32 байта. Slot ctx: DWORD0 =
    Route(0) | Speed<<20 | Port<<24; DWORD1 = MaxExitLat(0) | MPS<<16
    (FS/LS=8, HS=64, SS=512); DWORD3 = SlotID | ContextEntries(1)<<27.
    BSR(TRB d3 bit4) = 1 если скорость >= HS. DCBAAP[slot] = output ctx.
  - Потом контрольные передачи (EP0) через Doorbell[slot]=0.
- Проверка в QEMU: `-device qemu-xhci` + `-device usb-kbd` (порты/перечисление),
  `-device usb-net` (CDC-сеть) для интеграции в net-стек.

### Фаза B — перечисление устройств + usb-net
- Address Device → Get Descriptor (дескриптор устройства/конфигурации) →
  Set Configuration. Контрольные передачи EP0 (Setup/Status/Data).
- USB-классы: hub, HID (kbd), CDC ECM (usb-net). Интеграция usb-net в
  существующий net-стек как второй NIC (или замену RTL8139).
- IRQ: пока polling (как NIC), потом MSI-X.

### Фаза C — реальное железо + WiFi
- Загрузка на реальном ПК (мультибут2 есть; проверить фреймбуфер/тайминги).
- Драйвер конкретного WiFi-чипа (зависит от модели адаптера пользователя! —
  уточнить: чип, vendor:device). Часто нужна загрузка firmware.
- Стек 802.11: скан сетей, ассоциация с роутером.
- WPA2/WPA3: AES-CCMP, handshake (EAPOL), PBKDF2. Это криптография.

---

## 7. История сессий (коротко)

- **2026-08-15 — установщик: pkexec → sudo.** В live-сессии pkexec
  (Debian 12+: отдельный пакет) не срабатывал: висел при автозапуске и
  возвращал "Not authorized" (RC=127) даже с разрешающим polkit-правилом
  (`10-foxiwium.rules`), хотя `pkcheck` от root подтверждал авторизацию.
  Обнаружены и исправлены три сопутствующие причины: (1) пакет `pkexec` не
  был установлен; (2) overlay-файлы после `cp -a` сохраняли владельца uid 1000
  хоста (в госте это пользователь `fox`) — добавлена нормализация владельцев
  в STEP 5 `build-rootfs.sh` (root:root, `/etc/polkit-1/rules.d` —
  root:polkitd 0750, gid резолвится из rootfs/etc/group); (3) у live-пользователя
  не было passwordless sudo — добавлен `etc/sudoers.d/foxiwium` (NOPASSWD).
  Итог: обёртка `calamares-install-foxiwium` запускает установщик через
  `sudo -E /usr/bin/calamares` (sudo сохраняет DISPLAY/XAUTHORITY), polkit-правило
  удалено, `pkexec` больше не ставится. Проверено в QEMU: окно установщика
  открывается. Остался сквозной install-тест.

- **2026-08-14 — найден и исправлен корень трёх сносов HOST `/dev`.**
  Причина: `findmnt -R -n -o TARGET "$ROOTFS"` молча возвращает НИЧЕГО
  (rc=1), если `$ROOTFS` — обычная директория, а не точка монтирования.
  Защита «проверил, что в rootfs нет bind-mount'ов /dev,/sys,/proc» выглядела
  рабочей, но была пустой → `rm -rf rootfs` спускался в bind-mount и стирал
  host `/dev`. Исправлено во всех трёх местах (`scripts/build-rootfs.sh`,
  `scripts/create-iso.sh`, `Makefile deepclean`): вместо `findmnt -R $ROOTFS`
  теперь `findmnt -n -r -o TARGET | awk` по префиксу `$ROOTFS/`
  (функция `mounts_under()`), плюс размонтирование deepest-first
  (`length`-сортировка). Проверено тестами: mount под rootfs детектится,
  отказ от `rm -rf` срабатывает, после unmount каталог удаляется безопасно.
  Проект ISO собран и загружается в QEMU до login (systemd `running`,
  live-overlay, DHCP 10.0.2.15, `curl example.com` отдаёт HTML).
- Сессия ранних отладок RTL8139: RX-гонка QEMU slirp, ROK раньше DMA-записи.
  Копировался нулевой кадр, пока не добавили PIO-выходы в receive().
- DNS-баги: (1) ID сравнения с уже инкрементированным `dns_id` → добавлен
  `dns_pending_id`; (2) `dns_handle` получал указатель на UDP-заголовок вместо
  DNS-пейлоада → `dns_handle(udp + 8, len - 8)`.
- Терминальные команды были заглушками («Name or service not known») →
  переписаны `cmd_ping/cmd_curl/cmd_wget` на реальную сеть.
- Отсутствие PIO-выхода в receive() при пустом кольце → busy-wait не получал
  ответов → добавлен yield в receive() и для пустого случая.
- HTTP-стек переписан на асинхронный (`http_begin/http_poll/http_cancel`),
  браузер грузит страницы по кадрам (browser::update() в main-loop).
- ARP-truthy баг: `if (arp_lookup())` всегда true (`-1` truthy) → первый DNS
  уходил с пустым ARP-кэшем и дропался в `ip_send`. Фикс `== 1` + немедленный
  первый ARP (`dns_arp_started`). До фикса `http_get=-3`, после — стабильно 511.
- Флаки (-3/-5) при убранных debug-принтах: debug (outb 0xE9) менял тайминги.
  Устойчивый фикс — PIO-выходы после TX в `send()` + усиление выходов в
  `receive()`. 6/6 прогонов 511/511.
- Поиск: DDG принудительно редиректит http→https → найден Bing RSS по чистому
  http (прямые ссылки, ~4КБ). `navigate()` → bing, `rss_to_html()` → ссылки.
- Решение пользователя: развивать USB XHCI + WiFi (не TLS в первую очередь,
  не e1000).

## 8. Куда смотреть (карта файлов)

- `kernel/drivers/rtl8139.{h,cpp}` — NIC.
- `kernel/drivers/net.{h,cpp}` — протоколы: http_begin:889, http_poll:1064,
  http_get:1082, http_cancel:909, arp_lookup:156, arp_send_request:179,
  dns_send_query, tcp_poll, parse_url:754 (https→−1).
- `kernel/apps/browser.h` — браузер (url_is_http:110, load:664, update:688,
  navigate:753, rss_to_html:210, поиск через Bing RSS).
- `kernel/apps/commands.h` — терминал (cmd_ping:1399, cmd_curl, cmd_wget).
- `kernel/main.cpp` — init (net::init:1450), панель (draw_panel:387, кнопка
  питания:475/1821), main-loop (net::poll + browser::update:1580, browser::handle_key).
- `kernel/mm/{vmm.h,pmm.h,heap.h}` — вирт./физ. память, куча.
- `kernel/fs/vfs.h` — VFS (макс. файл 4096 байт, MAX_NODES 512).
- `Makefile` — авто-глоб по kernel/**/*.cpp, новые .cpp подхватываются сами.
