# Playerbox (Luminance player)

USB-videolooper til Raspberry Pi 5. Stik i → en video looper sømløst i 4K (25p). Bitfocus Companion på samme boks kan skifte video. Stik ud → logo-skærm. Strøm på = afspilning.

## Hardware

- Raspberry Pi 5 + officiel Active Cooler
- Officiel 27 W (5V/5A) strømforsyning – svagere forsyning begrænser USB-strøm
- SD-kort (16 GB+)
- Micro-HDMI → HDMI kabel i **HDMI0** (porten nærmest USB-C strøm)
- Netværkskabel (wifi er slået fra)

## Installation

1. Flash **Raspberry Pi OS Lite (64-bit)** med Raspberry Pi Imager. Brugernavn `pi` + kode, SSH slået til.
2. **Før første boot:** åbn SD-kortets boot-drev i Windows, åbn `cmdline.txt` og slet ordet ` resize` (resten af linjen skal blive stående, stadig én linje). Ellers fylder systemet hele kortet, og der er ingen plads til Companion-partitionen.
3. Boot Pi'en på et net **med DHCP** (fx hjemme) og kopiér denne mappe til Pi'en:
   ```bash
   scp -r Playerbox pi@playerbox.local:
   ```
   Mappen skal indeholde `authorized_keys` (din PC's offentlige SSH-nøgle) – ellers forbliver password-login slået til.
4. På Pi'en:
   ```bash
   sudo bash Playerbox/install.sh
   sudo reboot
   ```
5. Sæt fast IP mm. i `Luminance_player.conf` (se nedenfor), før boksen flyttes til et net uden DHCP.

**Kun Companion (fx Pi 4, ingen afspiller):** samme trin, men kør `sudo bash Playerbox/install.sh --companion-only`. Springer afspiller, logo-skærme og mpv over; Companion kører altid (uanset `COMPANION=`). Sæt eget `HOSTNAME` i `Luminance_player.conf`.

Installeren laver Companion-partitionen, installerer Companion, slår wifi, bluetooth og login-prompt fra og gør SD-kortet **read-only** – strømmen kan hives når som helst. SSH virker kun med nøgle.

## Indhold på USB-stikket

- Videofiler (`.mp4 .mkv .mov .m4v .ts`) i **roden** af stikket. Undermapper ignoreres.
- Nummereres efter filnavn: `01_intro.mp4` = fil 1, `02_scene.mp4` = fil 2 … (`2` kommer før `10`).
- FAT32, exFAT og NTFS virker.

**4K skal være 25p** (eller 24/30p). 4K50/60 giver skæve og sorte billeder på Pi 5 – grænsen er Pi'ens hukommelsesbåndbredde, ikke kabel eller software. 1080p50 er fint.

Encode til 4K 25p (HEVC er påkrævet for 4K hardware-afspilning):

```bash
ffmpeg -i input.mov -vf fps=25 -c:v libx265 -preset slow -crf 20 -pix_fmt yuv420p -tag:v hvc1 -c:a aac out.mp4
```

### `playmode.txt` (valgfri, i roden af stikket)

```
LOOP_ALL=0              # 0 = loop én fil (fil 1, skift via Companion)
                        # 1 = loop alle filer i rækkefølge
#MODE=1920x1080@50      # skærm-mode til netop dette indhold (ellers boksens)
```

Uden filen: `LOOP_ALL=0`. Med `LOOP_ALL=1` sættes filerne sammen til én strøm – så **skal alle filer have samme codec, opløsning, fps og lydformat** (encode dem med samme kommando).

## Boks-indstillinger: `Luminance_player.conf`

Ligger på SD-kortets boot-partition – sæt kortet i en PC og redigér. Se kommentarerne i filen.

- `HOSTNAME` – navn på netværket (`<navn>.local`). Giv hver boks sit eget.
- `IP` / `GATEWAY` – fast IP, påkrævet på net uden DHCP. Fx `IP=192.168.10.50/24` (husk `/24`).
- `COMPANION=1` – Companion kører på denne boks.
- `MODE` – standard skærm-mode = videoens opløsning og fps. Standard `3840x2160@25`. Mange 4K-skærme beder selv om 1080p – derfor sætter boksen altid mode. Tilgængelige modes: `cat /sys/class/drm/card*-HDMI-A-1/modes`

## Companion

Web-UI: `http://<boksens-ip>:8000`. Sæt et admin-password under Settings → Advanced (beskytter kun mod tilfældige brugere). Eksportér konfigurationen, når den er færdig, og gem filen.

Companion styrer afspilleren med **Generic: SSH**-modulet:

- Host `127.0.0.1`, bruger `pi`, private key: indholdet af `sudo cat ~/.ssh/companion_ed25519` på boksen
- Kommandoer:

| Kommando | Virkning |
|---|---|
| `playerbox-ctl play 3` | Loop fil 3 (skifter med det samme) |
| `playerbox-ctl all` | Loop alle filer i rækkefølge |
| `playerbox-ctl restart` | Aktuel video forfra |
| `playerbox-ctl stop` | Vis logo-skærm |

Stik ind igen → starter forfra på fil 1 (eller alle, med `LOOP_ALL=1`). Samme kommandoer virker via SSH fra andre maskiner på nettet.

Companions data ligger på en separat skrivbar partition (`/var/lib/companion`), så den overlever genstart, selvom resten af kortet er read-only.

## Ændringer på selve Pi'en (fx nyt logo, Companion-opdatering)

SD-kortet er read-only, så først:

```bash
sudo raspi-config nonint do_overlayfs 1
sudo reboot
```

Nyt logo: erstat `Playerbox/logo.svg` (skaleres automatisk), kør `sudo bash Playerbox/install.sh` igen og genstart. Installeren gør kortet read-only igen. Companion opdateres med `sudo companion-update`, derefter `sudo raspi-config nonint do_overlayfs 0` og genstart.

## Testtjekliste (første boks)

- [ ] Uden stick: logo + "Indsæt USB med videofil"
- [ ] Stick uden videoer: "Ingen videofiler fundet på USB"
- [ ] Skærmen kører 2160p25
- [ ] Fil 1 looper sømløst uden skæve/sorte frames
- [ ] `playerbox-ctl play 2` → skifter til fil 2; `all` → alle filer i loop; `stop` → logo; `restart` → forfra
- [ ] `playmode.txt` med `LOOP_ALL=1` → alle filer looper fra start
- [ ] Stick ud → logo-skærm og lyden stopper. Stick ind → afspiller igen
- [ ] Hiv strømmen under afspilning, sæt i igen → afspiller igen
- [ ] `COMPANION=1` → web-UI på port 8000; config overlever genstart
- [ ] Companion-knap med `playerbox-ctl play 2` virker
- [ ] `IP=` sat → boksen svarer på den IP; `HOSTNAME=` → `<navn>.local`
- [ ] SSH med nøgle virker, med password afvises

## Teknik (hvorfor sådan)

mpv kører inde i **labwc** (minimal Wayland-compositor, ingen desktop) med `--vo=dmabuf-wayland`: de hardware-afkodede frames sendes direkte til skærmen uden kopi. Testet på Pi 5: mpv direkte på DRM tabte de fleste frames i 4K (GL) eller viste skæve frames (overlay-plan).

`ffmpeg` (uden omkodning) looper filen/filerne som én uendelig strøm, som mpv afspiller. mpv ser aldrig et filskift eller en spole-tilbage, så decoderen genstarter aldrig – det giver sømløse loops. (mpv's egen EDL-afspilning blandede frames fra gammel og ny fil ved skiftet.)

`playerbox-ctl` skriver til en fifo (`/run/playerbox.ctl`), som afspilleren lytter på.

Fejlsøgning: `journalctl -u playerbox -b`
