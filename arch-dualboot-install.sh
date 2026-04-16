#!/usr/bin/env bash
# =============================================================================
#  ARCH LINUX - DUAL BOOT INSTALLER (Windows + Arch + GRUB)
#  Auteur : généré automatiquement - à lancer depuis le live ISO Arch
#  GitHub : mets ce fichier dans ton repo et lance-le avec :
#           bash arch-dualboot-install.sh
# =============================================================================
# CE SCRIPT FAIT :
#   1. Détecte UEFI ou BIOS legacy
#   2. Liste tes disques et partitions libres
#   3. Crée les partitions Arch (root + swap optionnel)
#   4. Installe le système de base
#   5. Configure la locale, le hostname, le réseau
#   6. Installe GRUB avec os-prober → détecte Windows automatiquement
#   7. Applique les correctifs anti-kernel-panic courants
# =============================================================================

set -euo pipefail

# ─── COULEURS ────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERREUR]${NC} $*"; exit 1; }
section() { echo -e "\n${BOLD}${BLUE}══════════════════════════════════════════${NC}"; \
            echo -e "${BOLD}${BLUE}  $*${NC}"; \
            echo -e "${BOLD}${BLUE}══════════════════════════════════════════${NC}\n"; }

confirm() {
    read -rp "$(echo -e "${YELLOW}$* [o/N] ${NC}")" ans
    [[ "${ans,,}" == "o" ]]
}

# ─── VÉRIFICATIONS INITIALES ─────────────────────────────────────────────────
section "Vérification de l'environnement"

[[ $EUID -eq 0 ]] || error "Lance ce script en root (sudo bash ...)"

# Vérifier qu'on est bien dans un live ISO Arch
if ! command -v pacstrap &>/dev/null; then
    error "pacstrap introuvable. Lance ce script depuis le live ISO Arch Linux !"
fi

# Détection UEFI vs BIOS
if [[ -d /sys/firmware/efi/efivars ]]; then
    BOOT_MODE="UEFI"
    success "Mode UEFI détecté"
else
    BOOT_MODE="BIOS"
    warn "Mode BIOS/Legacy détecté (pas UEFI)"
fi

# Connexion internet
info "Vérification de la connexion internet..."
if ! ping -c 1 archlinux.org &>/dev/null; then
    warn "Pas de connexion internet détectée."
    echo ""
    echo "  Solutions :"
    echo "  - WiFi : lance 'iwctl' puis :"
    echo "      device list"
    echo "      station wlan0 scan"
    echo "      station wlan0 connect TON_SSID"
    echo "  - Ethernet : normalement auto, vérifie le câble"
    echo ""
    confirm "Continuer quand même (non recommandé) ?" || exit 1
fi

# ─── CONFIGURATION UTILISATEUR ───────────────────────────────────────────────
section "Configuration du système"

read -rp "$(echo -e "${CYAN}Nom d'hôte (ex: archlinux) : ${NC}")" HOSTNAME
[[ -z "$HOSTNAME" ]] && HOSTNAME="archlinux"

read -rp "$(echo -e "${CYAN}Nom d'utilisateur : ${NC}")" USERNAME
[[ -z "$USERNAME" ]] && error "Le nom d'utilisateur ne peut pas être vide"

echo -e "${CYAN}Mot de passe pour $USERNAME :${NC}"
read -rsp "" USER_PASS; echo
read -rsp "Confirme le mot de passe : " USER_PASS2; echo
[[ "$USER_PASS" == "$USER_PASS2" ]] || error "Les mots de passe ne correspondent pas"

echo -e "${CYAN}Mot de passe root (laisse vide = même que $USERNAME) :${NC}"
read -rsp "" ROOT_PASS; echo
[[ -z "$ROOT_PASS" ]] && ROOT_PASS="$USER_PASS"

# Locale
echo ""
echo "Choix de la locale :"
echo "  1) fr_FR.UTF-8  (Français France)"
echo "  2) fr_BE.UTF-8  (Français Belgique)"
echo "  3) fr_CH.UTF-8  (Français Suisse)"
echo "  4) en_US.UTF-8  (English US)"
read -rp "Choix [1-4] (défaut: 1) : " locale_choice
case "${locale_choice:-1}" in
    2) LOCALE="fr_BE.UTF-8"; KEYMAP="be-latin1" ;;
    3) LOCALE="fr_CH.UTF-8"; KEYMAP="fr_CH" ;;
    4) LOCALE="en_US.UTF-8"; KEYMAP="us" ;;
    *) LOCALE="fr_FR.UTF-8"; KEYMAP="fr-latin9" ;;
esac
success "Locale: $LOCALE | Clavier: $KEYMAP"

# Timezone
TIMEZONE="Europe/Paris"
read -rp "$(echo -e "${CYAN}Timezone (défaut: Europe/Paris) : ${NC}")" tz_input
[[ -n "$tz_input" ]] && TIMEZONE="$tz_input"

# ─── SÉLECTION DU DISQUE ─────────────────────────────────────────────────────
section "Sélection du disque"

echo "Disques disponibles :"
echo ""
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT,LABEL | grep -E "disk|part"
echo ""

warn "ATTENTION : Windows est sur l'un de ces disques. Ne le touche PAS."
warn "Tu dois avoir de l'espace NON ALLOUÉ pour Arch (au moins 20 Go recommandé)."
echo ""

read -rp "$(echo -e "${CYAN}Sur quel disque installer Arch ? (ex: sda, nvme0n1, sdb) : ${NC}")" DISK_INPUT
DISK="/dev/${DISK_INPUT}"
[[ -b "$DISK" ]] || error "Disque $DISK introuvable !"

echo ""
echo "Partitions actuelles sur $DISK :"
fdisk -l "$DISK" 2>/dev/null || parted "$DISK" print
echo ""

# ─── PARTITIONNEMENT ─────────────────────────────────────────────────────────
section "Partitionnement"

echo "Options :"
echo "  1) Créer automatiquement les partitions Arch sur l'espace libre"
echo "  2) Utiliser des partitions existantes (déjà créées)"
read -rp "Choix [1/2] : " part_mode

if [[ "${part_mode}" == "2" ]]; then
    # Mode manuel : l'utilisateur indique ses partitions
    echo ""
    warn "Mode manuel : entre les numéros de tes partitions existantes."

    if [[ "$BOOT_MODE" == "UEFI" ]]; then
        read -rp "Partition EFI EXISTANTE (ex: sda1, nvme0n1p1) - celle de Windows suffit : " EFI_PART_INPUT
        EFI_PART="/dev/${EFI_PART_INPUT}"
        [[ -b "$EFI_PART" ]] || error "Partition EFI $EFI_PART introuvable"
        USE_EXISTING_EFI=true
    fi

    read -rp "Partition ROOT pour Arch (ex: sda3, nvme0n1p5) : " ROOT_PART_INPUT
    ROOT_PART="/dev/${ROOT_PART_INPUT}"
    [[ -b "$ROOT_PART" ]] || error "Partition Root $ROOT_PART introuvable"

    read -rp "Partition SWAP (laisser vide si pas de swap) : " SWAP_PART_INPUT
    [[ -n "$SWAP_PART_INPUT" ]] && SWAP_PART="/dev/${SWAP_PART_INPUT}" || SWAP_PART=""

    echo ""
    warn "Résumé :"
    [[ "$BOOT_MODE" == "UEFI" ]] && echo "  EFI  : $EFI_PART (partagée avec Windows)"
    echo "  Root : $ROOT_PART"
    [[ -n "$SWAP_PART" ]] && echo "  Swap : $SWAP_PART"
    confirm "Confirmer et formater ROOT (les données seront effacées) ?" || exit 1

else
    # Mode automatique : créer les partitions
    echo ""
    echo "Taille de la partition ROOT pour Arch :"
    read -rp "Taille en Go (défaut: 40) : " ROOT_SIZE_INPUT
    ROOT_SIZE="${ROOT_SIZE_INPUT:-40}"

    echo ""
    confirm "Veux-tu une partition SWAP ?" && CREATE_SWAP=true || CREATE_SWAP=false

    if [[ "$CREATE_SWAP" == true ]]; then
        read -rp "Taille du SWAP en Go (défaut: 4) : " SWAP_SIZE_INPUT
        SWAP_SIZE="${SWAP_SIZE_INPUT:-4}"
    fi

    echo ""
    warn "DERNIER AVERTISSEMENT : On va créer des partitions sur $DISK"
    warn "L'espace libre sera utilisé. Windows ne sera PAS touché."
    confirm "Continuer ?" || exit 1

    # Détecter le type de table de partitions
    PART_TABLE=$(parted -s "$DISK" print 2>/dev/null | grep "Partition Table" | awk '{print $3}')

    # Déterminer le dernier secteur libre
    info "Calcul de l'espace disponible..."
    LAST_END=$(parted -s "$DISK" unit MiB print free 2>/dev/null | grep "Free Space" | tail -1 | awk '{print $1}' | tr -d 'MiB')

    if [[ -z "$LAST_END" ]]; then
        error "Impossible de détecter l'espace libre sur $DISK. Utilise cfdisk ou GParted d'abord pour créer l'espace libre, puis relance le script en mode 2."
    fi

    FREE_START=$(parted -s "$DISK" unit MiB print free 2>/dev/null | grep "Free Space" | tail -1 | awk '{print $1}' | tr -d 'MiB')
    FREE_END=$(parted -s "$DISK" unit MiB print free 2>/dev/null | grep "Free Space" | tail -1 | awk '{print $2}' | tr -d 'MiB')
    FREE_TOTAL=$(echo "$FREE_END - $FREE_START" | bc)

    info "Espace libre détecté : ${FREE_TOTAL} MiB à partir de ${FREE_START} MiB"

    REQUIRED=$((ROOT_SIZE * 1024))
    [[ "$CREATE_SWAP" == true ]] && REQUIRED=$((REQUIRED + SWAP_SIZE * 1024))

    if (( $(echo "$FREE_TOTAL < $REQUIRED" | bc -l) )); then
        error "Pas assez d'espace libre ! Disponible: ${FREE_TOTAL}MiB, Requis: ${REQUIRED}MiB"
    fi

    # Obtenir le prochain numéro de partition
    NEXT_PART_NUM=$(parted -s "$DISK" print 2>/dev/null | grep -E "^\s+[0-9]+" | tail -1 | awk '{print $1+1}')
    [[ -z "$NEXT_PART_NUM" ]] && NEXT_PART_NUM=1

    # Préfixe pour les partitions (nvme utilise p1, p2...)
    if [[ "$DISK" == *"nvme"* ]] || [[ "$DISK" == *"mmcblk"* ]]; then
        PART_PREFIX="${DISK}p"
    else
        PART_PREFIX="${DISK}"
    fi

    CUR_START="$FREE_START"

    if [[ "$CREATE_SWAP" == true ]]; then
        SWAP_END=$(echo "$CUR_START + $SWAP_SIZE * 1024" | bc)
        info "Création partition SWAP : ${CUR_START}MiB → ${SWAP_END}MiB"
        parted -s "$DISK" mkpart primary linux-swap "${CUR_START}MiB" "${SWAP_END}MiB"
        SWAP_PART="${PART_PREFIX}${NEXT_PART_NUM}"
        NEXT_PART_NUM=$((NEXT_PART_NUM + 1))
        CUR_START="$SWAP_END"
    fi

    ROOT_END=$(echo "$CUR_START + $ROOT_SIZE * 1024" | bc)
    info "Création partition ROOT : ${CUR_START}MiB → ${ROOT_END}MiB"
    parted -s "$DISK" mkpart primary ext4 "${CUR_START}MiB" "${ROOT_END}MiB"
    ROOT_PART="${PART_PREFIX}${NEXT_PART_NUM}"

    # EFI : réutiliser celle de Windows
    if [[ "$BOOT_MODE" == "UEFI" ]]; then
        info "Recherche de la partition EFI existante (Windows)..."
        EFI_PART=$(fdisk -l 2>/dev/null | grep "EFI System" | head -1 | awk '{print $1}')
        if [[ -z "$EFI_PART" ]]; then
            EFI_PART=$(lsblk -o NAME,PARTTYPE -J 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
for bd in d.get('blockdevices',[]):
    for p in bd.get('children',[]):
        if p.get('parttype','').lower() == 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b':
            print('/dev/'+p['name'])
" 2>/dev/null | head -1)
        fi
        [[ -z "$EFI_PART" ]] && error "Partition EFI introuvable ! Vérifie que Windows est bien installé en UEFI."
        USE_EXISTING_EFI=true
        success "Partition EFI Windows trouvée : $EFI_PART"
    fi

    # Réactualiser la table de partitions
    partprobe "$DISK" 2>/dev/null || true
    sleep 2
fi

# ─── FORMATAGE ───────────────────────────────────────────────────────────────
section "Formatage des partitions"

info "Formatage ROOT ($ROOT_PART) en ext4..."
mkfs.ext4 -F "$ROOT_PART"
success "Root formaté"

if [[ -n "${SWAP_PART:-}" ]]; then
    info "Formatage SWAP ($SWAP_PART)..."
    mkswap "$SWAP_PART"
    success "Swap formaté"
fi

# ─── MONTAGE ─────────────────────────────────────────────────────────────────
section "Montage des partitions"

mount "$ROOT_PART" /mnt
success "Root monté sur /mnt"

if [[ "$BOOT_MODE" == "UEFI" ]]; then
    mkdir -p /mnt/boot/efi
    mount "$EFI_PART" /mnt/boot/efi
    success "EFI monté sur /mnt/boot/efi"
fi

if [[ -n "${SWAP_PART:-}" ]]; then
    swapon "$SWAP_PART"
    success "Swap activé"
fi

# ─── MIROIRS ─────────────────────────────────────────────────────────────────
section "Optimisation des miroirs"

info "Mise à jour de la liste des miroirs..."
cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.bak

# Utiliser reflector si disponible, sinon mettre les miroirs FR en tête
if command -v reflector &>/dev/null; then
    reflector --country France,Belgium,Germany --age 24 --protocol https \
              --sort rate --save /etc/pacman.d/mirrorlist 2>/dev/null && \
        success "Miroirs optimisés avec reflector" || \
        warn "reflector a échoué, utilisation des miroirs par défaut"
else
    # Ajouter manuellement des miroirs FR rapides
    cat > /etc/pacman.d/mirrorlist << 'MIRRORS'
# Miroirs France/Europe optimisés
Server = https://mirror.theairnet.fr/archlinux/$repo/os/$arch
Server = https://archlinux.mirrors.ovh.net/archlinux/$repo/os/$arch
Server = https://mirror.cyberbits.eu/archlinux/$repo/os/$arch
Server = https://mirrors.ircam.fr/pub/archlinux/$repo/os/$arch
Server = https://arch.mirror.constant.com/$repo/os/$arch
MIRRORS
    success "Miroirs FR configurés manuellement"
fi

# ─── INSTALLATION DE BASE ────────────────────────────────────────────────────
section "Installation du système de base"

info "Installation des paquets de base (cela peut prendre 5-15 minutes)..."

pacstrap /mnt \
    base \
    base-devel \
    linux \
    linux-headers \
    linux-firmware \
    intel-ucode \
    amd-ucode \
    networkmanager \
    grub \
    efibootmgr \
    os-prober \
    ntfs-3g \
    dosfstools \
    sudo \
    vim \
    nano \
    git \
    curl \
    wget \
    bash-completion \
    man-db \
    man-pages

success "Paquets de base installés"

# ─── GÉNÉRATION DU FSTAB ─────────────────────────────────────────────────────
section "Génération du fstab"

genfstab -U /mnt >> /mnt/etc/fstab
success "fstab généré"
echo ""
cat /mnt/etc/fstab

# ─── CONFIGURATION IN-CHROOT ─────────────────────────────────────────────────
section "Configuration du système (chroot)"

# Créer le script à exécuter dans le chroot
cat > /mnt/root/configure.sh << CHROOT_SCRIPT
#!/bin/bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; NC='\033[0m'
info()    { echo -e "\${CYAN}[INFO]\${NC}  \$*"; }
success() { echo -e "\${GREEN}[OK]\${NC}    \$*"; }

# ── TIMEZONE ──
info "Configuration timezone..."
ln -sf /usr/share/zoneinfo/${TIMEZONE} /etc/localtime
hwclock --systohc
success "Timezone: ${TIMEZONE}"

# ── LOCALE ──
info "Configuration locale..."
sed -i 's/#${LOCALE}/${LOCALE}/' /etc/locale.gen
# Toujours inclure aussi en_US pour la compatibilité
sed -i 's/#en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=${LOCALE}" > /etc/locale.conf
echo "KEYMAP=${KEYMAP}" > /etc/vconsole.conf
success "Locale configurée"

# ── HOSTNAME ──
echo "${HOSTNAME}" > /etc/hostname
cat > /etc/hosts << EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   ${HOSTNAME}.localdomain ${HOSTNAME}
EOF
success "Hostname: ${HOSTNAME}"

# ── RÉSEAU ──
info "Activation de NetworkManager..."
systemctl enable NetworkManager
success "NetworkManager activé"

# ── MOTS DE PASSE ──
info "Configuration des mots de passe..."
echo "root:${ROOT_PASS}" | chpasswd
success "Mot de passe root défini"

# ── UTILISATEUR ──
info "Création de l'utilisateur ${USERNAME}..."
useradd -m -G wheel,audio,video,optical,storage,network -s /bin/bash "${USERNAME}"
echo "${USERNAME}:${USER_PASS}" | chpasswd
success "Utilisateur ${USERNAME} créé"

# ── SUDO ──
sed -i 's/# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers
success "Sudo configuré pour le groupe wheel"

# ════════════════════════════════════════════════════════
#  ANTI-KERNEL-PANIC : MKINITCPIO
# ════════════════════════════════════════════════════════
info "Configuration mkinitcpio (correctifs kernel panic)..."

# Détecter les modules nécessaires selon le matériel
MODULES_EXTRA=""

# NVMe
if lspci 2>/dev/null | grep -qi nvme; then
    MODULES_EXTRA="\${MODULES_EXTRA} nvme nvme_core"
    echo "  → NVMe détecté, ajout des modules"
fi

# GPU NVIDIA
if lspci 2>/dev/null | grep -qi nvidia; then
    echo "  → GPU NVIDIA détecté"
    # NOTE: les drivers Nvidia seront à installer séparément après le boot
fi

# Chipset Intel
if lspci 2>/dev/null | grep -qi "Intel Corporation" | head -1; then
    MODULES_EXTRA="\${MODULES_EXTRA} i915"
fi

cat > /etc/mkinitcpio.conf << MKINIT
# mkinitcpio.conf - Optimisé anti-kernel-panic
MODULES=(\${MODULES_EXTRA})

# BINARIES vides = tout est dans les hooks
BINARIES=()
FILES=()

# HOOKS : ordre critique pour éviter les kernel panics
HOOKS=(base udev autodetect modconf block filesystems keyboard fsck)
MKINIT

info "Génération des initramfs..."
mkinitcpio -P
success "mkinitcpio configuré et régénéré"

# ════════════════════════════════════════════════════════
#  GRUB + DUAL BOOT
# ════════════════════════════════════════════════════════
info "Installation de GRUB..."

# Activer os-prober AVANT de générer le grub.cfg
sed -i 's/#GRUB_DISABLE_OS_PROBER=false/GRUB_DISABLE_OS_PROBER=false/' /etc/default/grub
# Si la ligne n'existait pas
grep -q "GRUB_DISABLE_OS_PROBER" /etc/default/grub || \
    echo "GRUB_DISABLE_OS_PROBER=false" >> /etc/default/grub

# Timeout visible pour choisir
sed -i 's/GRUB_TIMEOUT=5/GRUB_TIMEOUT=10/' /etc/default/grub

# Améliorer la résolution du menu GRUB
sed -i 's/#GRUB_GFXMODE=auto/GRUB_GFXMODE=auto/' /etc/default/grub

# Paramètres de boot supplémentaires anti-panic
CURRENT_CMDLINE=\$(grep "^GRUB_CMDLINE_LINUX_DEFAULT" /etc/default/grub | cut -d'"' -f2)
sed -i "s|GRUB_CMDLINE_LINUX_DEFAULT=\"\${CURRENT_CMDLINE}\"|GRUB_CMDLINE_LINUX_DEFAULT=\"\${CURRENT_CMDLINE} loglevel=3 quiet\"|" /etc/default/grub

if [[ "${BOOT_MODE}" == "UEFI" ]]; then
    info "Installation GRUB en mode UEFI..."
    grub-install --target=x86_64-efi --efi-directory=/boot/efi \
                 --bootloader-id=ArchLinux --recheck
else
    info "Installation GRUB en mode BIOS..."
    grub-install --target=i386-pc --recheck "${DISK}"
fi

info "Génération de grub.cfg (avec détection Windows)..."
# Monter les partitions Windows pour os-prober
mount --bind /proc /proc 2>/dev/null || true
os-prober
grub-mkconfig -o /boot/grub/grub.cfg

# Vérifier que Windows est bien détecté
if grep -qi "windows" /boot/grub/grub.cfg; then
    success "Windows détecté et ajouté au menu GRUB !"
else
    echo ""
    echo -e "\${RED}[ATTENTION]\${NC} Windows n'a pas été détecté automatiquement."
    echo "  → Ce n'est pas forcément un problème si Windows est sur un autre disque."
    echo "  → Après le premier boot, lance : sudo os-prober && sudo grub-mkconfig -o /boot/grub/grub.cfg"
fi

success "GRUB installé et configuré"

# ── SERVICES DE BASE ──
info "Activation des services..."
systemctl enable fstrim.timer    # Optimisation SSD
success "Services activés"

# ── RÉSUMÉ ──
echo ""
echo -e "\${GREEN}════════════════════════════════════════\${NC}"
echo -e "\${GREEN}  INSTALLATION TERMINÉE AVEC SUCCÈS !  \${NC}"
echo -e "\${GREEN}════════════════════════════════════════\${NC}"
echo ""
echo "  Hostname   : ${HOSTNAME}"
echo "  Utilisateur: ${USERNAME}"
echo "  Locale     : ${LOCALE}"
echo "  Timezone   : ${TIMEZONE}"
echo "  Boot mode  : ${BOOT_MODE}"
echo ""
echo "  GRUB configuré — au redémarrage tu verras le menu"
echo "  pour choisir entre Arch Linux et Windows."
echo ""

CHROOT_SCRIPT

chmod +x /mnt/root/configure.sh

# Passer les variables dans le chroot et exécuter
arch-chroot /mnt /root/configure.sh

# Nettoyer le script temporaire
rm /mnt/root/configure.sh

# ─── FIN ─────────────────────────────────────────────────────────────────────
section "Nettoyage et démontage"

info "Démontage des partitions..."
umount -R /mnt
[[ -n "${SWAP_PART:-}" ]] && swapoff "$SWAP_PART" 2>/dev/null || true
success "Partitions démontées"

echo ""
echo -e "${BOLD}${GREEN}╔══════════════════════════════════════════════╗${NC}"
echo -e "${BOLD}${GREEN}║   DUAL BOOT WINDOWS + ARCH LINUX INSTALLÉ   ║${NC}"
echo -e "${BOLD}${GREEN}╚══════════════════════════════════════════════╝${NC}"
echo ""
echo -e "  ${BOLD}Prochaine étape :${NC} retire la clé USB et redémarre !"
echo ""
echo -e "  ${CYAN}reboot${NC}"
echo ""
echo -e "  Au démarrage, GRUB s'affichera pendant ${BOLD}10 secondes${NC}"
echo -e "  pour te laisser choisir entre :"
echo -e "  • ${GREEN}Arch Linux${NC}"
echo -e "  • ${BLUE}Windows Boot Manager${NC}"
echo ""
echo -e "${YELLOW}  ════ APRÈS LE PREMIER BOOT ARCH ════${NC}"
echo -e "  Si Windows n'apparaît pas dans GRUB :"
echo -e "  ${CYAN}sudo os-prober${NC}"
echo -e "  ${CYAN}sudo grub-mkconfig -o /boot/grub/grub.cfg${NC}"
echo ""
echo -e "  Pour installer un environnement graphique (recommandé) :"
echo -e "  ${CYAN}sudo pacman -S gnome gdm && sudo systemctl enable gdm${NC}  (GNOME)"
echo -e "  ${CYAN}sudo pacman -S plasma sddm && sudo systemctl enable sddm${NC} (KDE)"
echo ""
