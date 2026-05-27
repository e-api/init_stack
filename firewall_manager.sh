#!/bin/bash

# Firewall Port Management Script for Debian 13
# CRUD operations for managing security group ports

set -e

# Check if terminal supports colors
if [[ -t 1 ]] && [[ -n "$TERM" ]] && [[ "$TERM" != "dumb" ]]; then
    # Terminal supports colors
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    CYAN='\033[0;36m'
    MAGENTA='\033[0;35m'
    WHITE='\033[1;37m'
    BOLD='\033[1m'
    NC='\033[0m' # No Color
else
    # No color support - use empty strings
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    CYAN=''
    MAGENTA=''
    WHITE=''
    BOLD=''
    NC=''
fi

# Configuration
BACKUP_DIR="/etc/firewall/backups"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
FIREWALL_TYPE=""

# Check if running as root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}This script must be run as root${NC}"
        exit 1
    fi
}

# Fix PATH for firewall tools
fix_path() {
    if [[ ":$PATH:" != *":/usr/sbin:"* ]]; then
        export PATH=$PATH:/usr/sbin
    fi
    if [[ ":$PATH:" != *":/usr/bin:"* ]]; then
        export PATH=$PATH:/usr/bin
    fi
}

# Create backup directory
init_backup_dir() {
    mkdir -p "$BACKUP_DIR"
}

# Detect and ensure firewall is available
detect_firewall() {
    echo -e "${YELLOW}Detecting firewall...${NC}"
    
    # Check for UFW
    if command -v ufw >/dev/null 2>&1; then
        FIREWALL_TYPE="ufw"
        echo -e "${GREEN}UFW firewall detected${NC}"
        
        # Check if active
        if ! ufw status 2>/dev/null | grep -q "Status: active"; then
            echo -e "${YELLOW}UFW is installed but not active${NC}"
            read -p "Enable UFW now? (Y/n): " -n 1 -r enable_ufw
            echo
            if [[ ! $REPLY =~ ^[Nn]$ ]]; then
                echo "y" | ufw enable
                echo -e "${GREEN}UFW enabled${NC}"
            fi
        else
            echo -e "${GREEN}UFW is active${NC}"
        fi
        return 0
    fi
    
    # Check for firewalld
    if command -v firewall-cmd >/dev/null 2>&1; then
        FIREWALL_TYPE="firewalld"
        echo -e "${GREEN}Firewalld detected${NC}"
        
        if ! systemctl is-active --quiet firewalld; then
            echo -e "${YELLOW}Firewalld is not running${NC}"
            systemctl start firewalld
            echo -e "${GREEN}Firewalld started${NC}"
        fi
        return 0
    fi
    
    # Check for nftables
    if command -v nft >/dev/null 2>&1 && nft list tables 2>/dev/null | grep -q "inet"; then
        FIREWALL_TYPE="nftables"
        echo -e "${GREEN}nftables firewall detected${NC}"
        return 0
    fi
    
    # Check for iptables
    if command -v iptables >/dev/null 2>&1; then
        FIREWALL_TYPE="iptables"
        echo -e "${GREEN}iptables firewall detected${NC}"
        return 0
    fi
    
    # No firewall found - offer to install
    echo -e "${RED}No firewall detected on this system${NC}"
    echo ""
    echo -e "${YELLOW}Available firewall options:${NC}"
    echo "  1) UFW (Uncomplicated Firewall) - Recommended for beginners"
    echo "  2) Firewalld - Feature-rich, good for complex setups"
    echo "  3) nftables - Modern Linux firewall"
    echo "  4) Exit without installing"
    echo ""
    
    while true; do
        read -p "Select firewall to install (1-4): " choice
        case $choice in
            1) install_ufw; break ;;
            2) install_firewalld; break ;;
            3) install_nftables; break ;;
            4) echo -e "${YELLOW}Exiting without firewall${NC}"; exit 0 ;;
            *) echo -e "${RED}Invalid option${NC}" ;;
        esac
    done
}

# Install UFW
install_ufw() {
    echo -e "${YELLOW}Installing UFW...${NC}"
    apt-get update -qq
    apt-get install -y ufw
    
    if ! command -v ufw >/dev/null 2>&1; then
        echo -e "${RED}UFW installation failed${NC}"
        exit 1
    fi
    
    FIREWALL_TYPE="ufw"
    echo -e "${GREEN}UFW installed successfully${NC}"
    
    # Add to PATH permanently
    if ! grep -q "/usr/sbin" /root/.bashrc 2>/dev/null; then
        echo 'export PATH=$PATH:/usr/sbin' >> /root/.bashrc
    fi
    export PATH=$PATH:/usr/sbin
    
    # Ask to enable
    read -p "Enable UFW now? (Y/n): " -n 1 -r enable_now
    echo
    if [[ ! $REPLY =~ ^[Nn]$ ]]; then
        echo "y" | ufw enable
        echo -e "${GREEN}UFW enabled${NC}"
    fi
}

# Install Firewalld
install_firewalld() {
    echo -e "${YELLOW}Installing Firewalld...${NC}"
    apt-get update -qq
    apt-get install -y firewalld
    
    if ! command -v firewall-cmd >/dev/null 2>&1; then
        echo -e "${RED}Firewalld installation failed${NC}"
        exit 1
    fi
    
    FIREWALL_TYPE="firewalld"
    systemctl start firewalld
    systemctl enable firewalld
    echo -e "${GREEN}Firewalld installed and started${NC}"
}

# Install nftables
install_nftables() {
    echo -e "${YELLOW}Installing nftables...${NC}"
    apt-get update -qq
    apt-get install -y nftables
    
    if ! command -v nft >/dev/null 2>&1; then
        echo -e "${RED}nftables installation failed${NC}"
        exit 1
    fi
    
    FIREWALL_TYPE="nftables"
    
    # Create basic configuration
    mkdir -p /etc/nftables
    cat > /etc/nftables/ruleset.conf << 'EOF'
#!/usr/sbin/nft -f

flush ruleset

table inet filter {
    chain input {
        type filter hook input priority 0; policy drop;
        
        # Allow loopback
        iif lo accept
        
        # Allow established connections
        ct state established,related accept
        
        # Allow ICMP
        ip protocol icmp accept
        ip6 nexthdr ipv6-icmp accept
        
        # Allow SSH (will be managed by this script)
        tcp dport 22 accept
    }
    
    chain forward {
        type filter hook forward priority 0; policy drop;
    }
    
    chain output {
        type filter hook output priority 0; policy accept;
    }
}
EOF
    
    systemctl enable nftables
    systemctl start nftables
    echo -e "${GREEN}nftables installed and started${NC}"
}

# Backup current firewall rules
backup_rules() {
    local backup_file="$BACKUP_DIR/firewall_backup_$TIMESTAMP"
    
    echo -e "${YELLOW}Backing up current firewall rules...${NC}"
    
    case $FIREWALL_TYPE in
        ufw)
            ufw status verbose > "$backup_file.ufw" 2>/dev/null
            ;;
        firewalld)
            firewall-cmd --list-all-zones > "$backup_file.firewalld" 2>/dev/null
            ;;
        nftables)
            nft list ruleset > "$backup_file.nft" 2>/dev/null
            ;;
        iptables)
            iptables-save > "$backup_file.iptables" 2>/dev/null
            ;;
    esac
    
    echo -e "${GREEN}Backup saved to: $backup_file${NC}"
}

# Validate port number
validate_port() {
    local port="$1"
    
    if ! [[ "$port" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Error: Port must be a number${NC}"
        return 1
    fi
    
    if [[ "$port" -lt 1 ]] || [[ "$port" -gt 65535 ]]; then
        echo -e "${RED}Error: Port must be between 1 and 65535${NC}"
        return 1
    fi
    
    return 0
}

# Validate protocol
validate_protocol() {
    local protocol="$1"
    
    case "${protocol,,}" in
        tcp|udp|both)
            return 0
            ;;
        *)
            echo -e "${RED}Error: Protocol must be tcp, udp, or both${NC}"
            return 1
            ;;
    esac
}

# ==================== CREATE - Add Port Rule ====================
create_port_rule() {
    echo ""
    echo "========================================="
    echo "  CREATE - Add New Firewall Port Rule"
    echo "========================================="
    echo ""
    
    # Get port number
    while true; do
        read -p "Enter port number: " port
        if validate_port "$port"; then
            break
        fi
    done
    
    # Get protocol
    while true; do
        read -p "Enter protocol (tcp/udp/both) [tcp]: " protocol
        protocol=${protocol:-tcp}
        if validate_protocol "$protocol"; then
            break
        fi
    done
    
    # Get description
    read -p "Enter rule description (optional): " description
    description=${description:-"Manual rule added $(date +%Y-%m-%d)"}
    
    # Check if rule already exists
    if check_port_exists "$port" "$protocol"; then
        echo -e "${YELLOW}Rule already exists for port $port/$protocol${NC}"
        read -p "Add anyway? (y/N): " -n 1 -r
        echo
        [[ ! $REPLY =~ ^[Yy]$ ]] && return
    fi
    
    # Add the rule based on firewall type
    case $FIREWALL_TYPE in
        ufw)
            if [[ "$protocol" == "both" ]]; then
                ufw allow "$port" comment "$description"
                echo -e "${GREEN}Added rule: allow $port (tcp & udp) - $description${NC}"
            else
                ufw allow "$port/$protocol" comment "$description"
                echo -e "${GREEN}Added rule: allow $port/$protocol - $description${NC}"
            fi
            ;;
        firewalld)
            if [[ "$protocol" == "both" ]]; then
                firewall-cmd --permanent --add-port="$port/tcp"
                firewall-cmd --permanent --add-port="$port/udp"
                firewall-cmd --reload
                echo -e "${GREEN}Added rule: allow $port (tcp & udp) - $description${NC}"
            else
                firewall-cmd --permanent --add-port="$port/$protocol"
                firewall-cmd --reload
                echo -e "${GREEN}Added rule: allow $port/$protocol - $description${NC}"
            fi
            ;;
        nftables)
            if [[ "$protocol" == "both" ]]; then
                nft add rule inet filter input tcp dport "$port" accept
                nft add rule inet filter input udp dport "$port" accept
                echo -e "${GREEN}Added rules: allow $port (tcp & udp) - $description${NC}"
            else
                nft add rule inet filter input "$protocol" dport "$port" accept
                echo -e "${GREEN}Added rule: allow $port/$protocol - $description${NC}"
            fi
            nft list ruleset > /etc/nftables/ruleset.conf
            ;;
        iptables)
            if [[ "$protocol" == "both" ]]; then
                iptables -A INPUT -p tcp --dport "$port" -j ACCEPT
                iptables -A INPUT -p udp --dport "$port" -j ACCEPT
                echo -e "${GREEN}Added rules: allow $port (tcp & udp) - $description${NC}"
            else
                iptables -A INPUT -p "$protocol" --dport "$port" -j ACCEPT
                echo -e "${GREEN}Added rule: allow $port/$protocol - $description${NC}"
            fi
            if [ -d "/etc/iptables" ]; then
                iptables-save > /etc/iptables/rules.v4
            fi
            ;;
    esac
    
    echo ""
    read -p "Press Enter to continue..."
}

# ==================== READ - List Port Rules ====================
read_port_rules() {
    echo ""
    echo "========================================="
    echo "  READ - List Firewall Port Rules"
    echo "========================================="
    echo ""
    
    case $FIREWALL_TYPE in
        ufw)
            echo "UFW Rules:"
            echo "----------"
            ufw status numbered 2>/dev/null || ufw status
            ;;
        firewalld)
            echo "Firewalld Rules:"
            echo "----------------"
            echo "Default zone: $(firewall-cmd --get-default-zone)"
            firewall-cmd --list-all
            ;;
        nftables)
            echo "nftables Rules:"
            echo "---------------"
            nft list ruleset 2>/dev/null | grep -E "dport|sport|table|chain" | head -50
            ;;
        iptables)
            echo "iptables Rules:"
            echo "---------------"
            iptables -L INPUT -n -v --line-numbers 2>/dev/null | head -50
            ;;
    esac
    
    echo ""
    read -p "Press Enter to continue..."
}

# ==================== UPDATE - Modify Port Rule ====================
update_port_rule() {
    echo ""
    echo "========================================="
    echo "  UPDATE - Modify Firewall Port Rule"
    echo "========================================="
    echo ""
    
    echo "Current rules:"
    read_port_rules_quick
    
    echo ""
    echo "Enter the port number you want to update:"
    read -p "Port: " old_port
    
    if ! validate_port "$old_port"; then
        return
    fi
    
    echo ""
    echo "Enter new port details:"
    
    while true; do
        read -p "New port number: " new_port
        if validate_port "$new_port"; then
            break
        fi
    done
    
    while true; do
        read -p "New protocol (tcp/udp/both) [tcp]: " protocol
        protocol=${protocol:-tcp}
        if validate_protocol "$protocol"; then
            break
        fi
    done
    
    read -p "New description (optional): " description
    description=${description:-"Updated rule $(date +%Y-%m-%d)"}
    
    # Delete old rule and create new one
    echo "Removing old rule for port $old_port..."
    delete_port_rule_silent "$old_port"
    
    echo "Adding new rule for port $new_port..."
    create_port_rule_silent "$new_port" "$protocol" "$description"
    
    echo -e "${GREEN}Rule updated successfully!${NC}"
    echo ""
    read -p "Press Enter to continue..."
}

# ==================== DELETE - Remove Port Rule ====================
delete_port_rule() {
    echo ""
    echo "========================================="
    echo "  DELETE - Remove Firewall Port Rule"
    echo "========================================="
    echo ""
    
    echo "Current rules:"
    read_port_rules_quick
    
    echo ""
    echo "Enter the port number to DELETE:"
    read -p "Port: " port
    
    if ! validate_port "$port"; then
        return
    fi
    
    echo ""
    read -p "Protocol to delete (tcp/udp/both) [both]: " protocol
    protocol=${protocol:-both}
    
    echo ""
    echo -e "${RED}Are you sure you want to delete port $port/$protocol?${NC}"
    read -p "This cannot be undone! (yes/NO): " confirm
    
    if [[ "$confirm" != "yes" ]]; then
        echo -e "${YELLOW}Delete cancelled${NC}"
        return
    fi
    
    delete_port_rule_silent "$port" "$protocol"
    echo -e "${GREEN}Rule deleted successfully!${NC}"
    echo ""
    read -p "Press Enter to continue..."
}

# Quick read for other functions
read_port_rules_quick() {
    case $FIREWALL_TYPE in
        ufw)
            ufw status numbered 2>/dev/null | head -20
            ;;
        firewalld)
            firewall-cmd --list-ports 2>/dev/null
            ;;
        nftables)
            nft list ruleset 2>/dev/null | grep "dport" | head -20
            ;;
        iptables)
            iptables -L INPUT -n --line-numbers 2>/dev/null | head -20
            ;;
    esac
}

# Check if port rule exists
check_port_exists() {
    local port="$1"
    local protocol="$2"
    
    case $FIREWALL_TYPE in
        ufw)
            if [[ "$protocol" == "both" ]]; then
                ufw status 2>/dev/null | grep -q "$port\b"
            else
                ufw status 2>/dev/null | grep -q "$port/$protocol"
            fi
            return $?
            ;;
        firewalld)
            firewall-cmd --list-ports 2>/dev/null | grep -q "$port/$protocol"
            return $?
            ;;
        nftables)
            nft list ruleset 2>/dev/null | grep -q "dport $port"
            return $?
            ;;
        iptables)
            iptables -L INPUT -n 2>/dev/null | grep -q "dpt:$port"
            return $?
            ;;
    esac
}

# Silent delete for use by other functions
delete_port_rule_silent() {
    local port="$1"
    local protocol="${2:-both}"
    
    case $FIREWALL_TYPE in
        ufw)
            if [[ "$protocol" == "both" ]]; then
                ufw delete allow "$port" 2>/dev/null || true
            else
                ufw delete allow "$port/$protocol" 2>/dev/null || true
            fi
            ;;
        firewalld)
            if [[ "$protocol" == "both" ]]; then
                firewall-cmd --permanent --remove-port="$port/tcp" 2>/dev/null || true
                firewall-cmd --permanent --remove-port="$port/udp" 2>/dev/null || true
            else
                firewall-cmd --permanent --remove-port="$port/$protocol" 2>/dev/null || true
            fi
            firewall-cmd --reload 2>/dev/null || true
            ;;
        nftables)
            echo -e "${YELLOW}Please remove nftables rule manually:${NC}"
            echo "  nft list ruleset -a | grep 'dport $port'"
            echo "  nft delete rule inet filter input handle <number>"
            ;;
        iptables)
            if [[ "$protocol" == "both" ]]; then
                iptables -D INPUT -p tcp --dport "$port" -j ACCEPT 2>/dev/null || true
                iptables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
            else
                iptables -D INPUT -p "$protocol" --dport "$port" -j ACCEPT 2>/dev/null || true
            fi
            if [ -d "/etc/iptables" ]; then
                iptables-save > /etc/iptables/rules.v4
            fi
            ;;
    esac
}

# Silent create for use by other functions
create_port_rule_silent() {
    local port="$1"
    local protocol="${2:-tcp}"
    local description="${3:-Manual rule}"
    
    case $FIREWALL_TYPE in
        ufw)
            if [[ "$protocol" == "both" ]]; then
                ufw allow "$port" comment "$description"
            else
                ufw allow "$port/$protocol" comment "$description"
            fi
            ;;
        firewalld)
            if [[ "$protocol" == "both" ]]; then
                firewall-cmd --permanent --add-port="$port/tcp"
                firewall-cmd --permanent --add-port="$port/udp"
            else
                firewall-cmd --permanent --add-port="$port/$protocol"
            fi
            firewall-cmd --reload
            ;;
        nftables)
            if [[ "$protocol" == "both" ]]; then
                nft add rule inet filter input tcp dport "$port" accept
                nft add rule inet filter input udp dport "$port" accept
            else
                nft add rule inet filter input "$protocol" dport "$port" accept
            fi
            nft list ruleset > /etc/nftables/ruleset.conf
            ;;
        iptables)
            if [[ "$protocol" == "both" ]]; then
                iptables -A INPUT -p tcp --dport "$port" -j ACCEPT
                iptables -A INPUT -p udp --dport "$port" -j ACCEPT
            else
                iptables -A INPUT -p "$protocol" --dport "$port" -j ACCEPT
            fi
            if [ -d "/etc/iptables" ]; then
                iptables-save > /etc/iptables/rules.v4
            fi
            ;;
    esac
}

# ==================== Backup Management ====================
manage_backups() {
    echo ""
    echo "========================================="
    echo "  Backup Management"
    echo "========================================="
    echo ""
    
    echo "Available backups:"
    ls -lh "$BACKUP_DIR/" 2>/dev/null || echo "No backups found"
    echo ""
    
    echo "1) Create new backup"
    echo "2) Restore from backup"
    echo "3) Delete old backups"
    echo "4) Return to main menu"
    echo ""
    read -p "Select option: " backup_choice
    
    case $backup_choice in
        1)
            backup_rules
            echo -e "${GREEN}Backup created${NC}"
            ;;
        2)
            echo -e "${RED}Not implemented yet - restore manually${NC}"
            ;;
        3)
            read -p "Delete backups older than how many days? " days
            find "$BACKUP_DIR" -type f -mtime +"$days" -delete
            echo -e "${GREEN}Old backups deleted${NC}"
            ;;
    esac
    
    echo ""
    read -p "Press Enter to continue..."
}

# ==================== Main Menu ====================
show_menu() {
    clear
    echo ""
    echo "=============================================="
    echo "   FIREWALL PORT MANAGEMENT - $FIREWALL_TYPE"
    echo "=============================================="
    echo ""
    echo "Firewall Status: $(check_firewall_status)"
    echo "Active Rules: $(count_rules)"
    echo ""
    echo "CRUD Operations:"
    echo "  1) Create - Add new port rule"
    echo "  2) Read   - List all port rules"
    echo "  3) Update - Modify existing port rule"
    echo "  4) Delete - Remove port rule"
    echo ""
    echo "Other Operations:"
    echo "  5) Backup current rules"
    echo "  6) Manage backups"
    echo "  7) Firewall service status"
    echo "  8) Enable/Disable firewall"
    echo ""
    echo "  0) Exit"
    echo ""
    echo "=============================================="
    echo ""
    read -p "Select an option [0-8]: " choice
    
    case $choice in
        1) create_port_rule ;;
        2) read_port_rules ;;
        3) update_port_rule ;;
        4) delete_port_rule ;;
        5) backup_rules; read -p "Press Enter to continue..." ;;
        6) manage_backups ;;
        7) show_firewall_status ;;
        8) toggle_firewall ;;
        0) 
            echo -e "${GREEN}Goodbye!${NC}"
            exit 0
            ;;
        *)
            echo -e "${RED}Invalid option${NC}"
            sleep 1
            ;;
    esac
}

# Check firewall status
check_firewall_status() {
    case $FIREWALL_TYPE in
        ufw)
            if ufw status 2>/dev/null | grep -q "Status: active"; then
                echo "Active"
            else
                echo "Inactive"
            fi
            ;;
        firewalld)
            if systemctl is-active --quiet firewalld; then
                echo "Active"
            else
                echo "Inactive"
            fi
            ;;
        nftables)
            if systemctl is-active --quiet nftables; then
                echo "Active"
            else
                echo "Inactive"
            fi
            ;;
        iptables)
            if iptables -L INPUT -n 2>/dev/null | grep -qv "Chain INPUT (policy ACCEPT)"; then
                echo "Rules Active"
            else
                echo "Default Policy"
            fi
            ;;
    esac
}

# Count active rules
count_rules() {
    case $FIREWALL_TYPE in
        ufw)
            local count=$(ufw status numbered 2>/dev/null | grep -c '^\[' || echo "0")
            echo "$count rules"
            ;;
        firewalld)
            local count=$(firewall-cmd --list-ports 2>/dev/null | tr ' ' '\n' | grep -c '/' || echo "0")
            echo "$count ports"
            ;;
        nftables)
            local count=$(nft list ruleset 2>/dev/null | grep -c "dport" || echo "0")
            echo "$count port rules"
            ;;
        iptables)
            local count=$(iptables -L INPUT -n --line-numbers 2>/dev/null | tail -n +3 | grep -c '' || echo "0")
            echo "$count rules"
            ;;
    esac
}

# Show detailed firewall status
show_firewall_status() {
    echo ""
    echo "========================================="
    echo "  Firewall Service Status"
    echo "========================================="
    echo ""
    
    case $FIREWALL_TYPE in
        ufw)
            echo "UFW Service:"
            systemctl status ufw --no-pager -l 2>/dev/null || true
            echo ""
            echo "UFW Rules:"
            ufw status verbose 2>/dev/null
            ;;
        firewalld)
            echo "Firewalld Service:"
            systemctl status firewalld --no-pager -l 2>/dev/null || true
            echo ""
            echo "Firewalld Configuration:"
            firewall-cmd --list-all
            ;;
        nftables)
            echo "nftables Service:"
            systemctl status nftables --no-pager -l 2>/dev/null || true
            echo ""
            echo "nftables Rules:"
            nft list ruleset 2>/dev/null
            ;;
        iptables)
            echo "iptables Rules:"
            iptables -L INPUT -n -v --line-numbers 2>/dev/null
            echo ""
            iptables -L FORWARD -n -v --line-numbers 2>/dev/null
            ;;
    esac
    
    echo ""
    read -p "Press Enter to continue..."
}

# Toggle firewall on/off
toggle_firewall() {
    case $FIREWALL_TYPE in
        ufw)
            if ufw status 2>/dev/null | grep -q "Status: active"; then
                read -p "Disable UFW? (yes/NO): " confirm
                if [[ "$confirm" == "yes" ]]; then
                    ufw disable
                    echo -e "${RED}UFW disabled${NC}"
                fi
            else
                read -p "Enable UFW? (Y/n): " -n 1 -r
                echo
                if [[ ! $REPLY =~ ^[Nn]$ ]]; then
                    echo "y" | ufw enable
                    echo -e "${GREEN}UFW enabled${NC}"
                fi
            fi
            ;;
        firewalld)
            if systemctl is-active --quiet firewalld; then
                read -p "Stop Firewalld? (yes/NO): " confirm
                if [[ "$confirm" == "yes" ]]; then
                    systemctl stop firewalld
                    echo -e "${RED}Firewalld stopped${NC}"
                fi
            else
                systemctl start firewalld
                echo -e "${GREEN}Firewalld started${NC}"
            fi
            ;;
        *)
            echo -e "${YELLOW}Toggle not supported for $FIREWALL_TYPE${NC}"
            ;;
    esac
    read -p "Press Enter to continue..."
}

# ==================== Main Script ====================
main() {
    check_root
    fix_path
    init_backup_dir
    
    # Clear screen and show header once
    clear
    echo ""
    echo "========================================="
    echo "  FIREWALL PORT MANAGEMENT SCRIPT"
    echo "========================================="
    echo ""
    
    detect_firewall
    backup_rules
    
    echo ""
    echo -e "${GREEN}Firewall $FIREWALL_TYPE is ready!${NC}"
    sleep 1
    
    # Main loop - only call show_menu from here
    while true; do
        show_menu
    done
}

# Run the script
main
