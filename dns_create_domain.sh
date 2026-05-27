#!/bin/bash

# DNS Domain Creation Script for BIND9
# Fixed version with proper NS glue records

# Get script directory (works even when script is moved/symlinked)
get_script_dir() {
    local source="${BASH_SOURCE[0]}"
    while [ -h "$source" ]; do
        local dir="$(cd -P "$(dirname "$source")" && pwd)"
        source="$(readlink "$source")"
        [[ $source != /* ]] && source="$dir/$source"
    done
    echo "$(cd -P "$(dirname "$source")" && pwd)"
}

SCRIPT_DIR="$(get_script_dir)"
SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
LOG_FILE="/var/log/dns_management.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
BIND_DIR="/etc/bind"
ZONES_DIR="/etc/bind/zones"
NAMED_CONF="/etc/bind/named.conf.local"
DEFAULT_TTL="3600"
REFRESH="86400"
RETRY="7200"
EXPIRE="3600000"
NEGATIVE_TTL="3600"

# Logging function
log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# Function to validate domain name
validate_domain() {
    local domain=$1
    if [[ ! $domain =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+$ ]]; then
        echo -e "${RED}Invalid domain name${NC}"
        return 1
    fi
    return 0
}

# Function to validate IP address
validate_ip() {
    local ip=$1
    if [[ $ip =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        IFS='.' read -r -a octets <<< "$ip"
        for octet in "${octets[@]}"; do
            if [[ $octet -lt 0 || $octet -gt 255 ]]; then
                echo -e "${RED}Invalid IP address${NC}"
                return 1
            fi
        done
        return 0
    fi
    echo -e "${RED}Invalid IP address format${NC}"
    return 1
}

# Function to check if running as root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}ERROR: This script must be run as root (use sudo)${NC}"
        echo -e "${YELLOW}Try: sudo $SCRIPT_NAME${NC}"
        exit 1
    fi
}

# Function to check BIND installation
check_bind() {
    if ! command -v named &> /dev/null; then
        echo -e "${RED}BIND9 is not installed${NC}"
        read -p "Do you want to install BIND9? (y/n): " -n 1 -r
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            echo -e "${YELLOW}Installing BIND9...${NC}"
            apt update && apt install -y bind9 bind9utils bind9-doc dnsutils
            systemctl enable bind9
        else
            exit 1
        fi
    fi
}

# Function to create zone directory
create_zone_directory() {
    if [ ! -d "$ZONES_DIR" ]; then
        sudo mkdir -p "$ZONES_DIR"
        sudo chown bind:bind "$ZONES_DIR"
        echo -e "${GREEN}Created zones directory: $ZONES_DIR${NC}"
    fi
}

# Function to create zone file (FIXED VERSION)
create_zone_file() {
    local domain=$1
    local ip=$2
    local ns1=$3
    local ns2=$4
    local soa=$5
    local serial=$(date +%Y%m%d%H)
    local zone_file="$ZONES_DIR/$domain.zone"
    
    # Extract nameserver hostnames (without domain if they're subdomains)
    # Check if nameserver is a subdomain of current domain
    if [[ $ns1 == *"$domain" ]]; then
        ns1_host=$(echo "$ns1" | sed "s/\.$domain$//")
    else
        ns1_host="$ns1"
    fi
    
    if [[ $ns2 == *"$domain" ]]; then
        ns2_host=$(echo "$ns2" | sed "s/\.$domain$//")
    else
        ns2_host="$ns2"
    fi
    
    cat > "$zone_file" << EOF
\$TTL $DEFAULT_TTL
@   IN  SOA $soa. admin.$domain. (
    $serial          ; Serial
    $REFRESH         ; Refresh
    $RETRY          ; Retry
    $EXPIRE         ; Expire
    $NEGATIVE_TTL   ; Negative Cache TTL
)

; Name Servers
@       IN  NS  $ns1.
@       IN  NS  $ns2.

; Nameserver Glue Records (A records for nameservers in the same domain)
; This is CRITICAL for BIND to resolve nameservers
$ns1_host   IN  A   $ip
$ns2_host   IN  A   $ip

; A Records
@       IN  A   $ip
*       IN  A   $ip          ; Wildcard A record for all subdomains
mail    IN  A   $ip
webmail IN  A   $ip
cp      IN  A   $ip
cpanel  IN  A   $ip
whm     IN  A   $ip
ftp     IN  A   $ip
www     IN  A   $ip

; CNAME Records
pop     IN  CNAME   mail.$domain.
imap    IN  CNAME   mail.$domain.
smtp    IN  CNAME   mail.$domain.

; MX Records
@       IN  MX  0   mail.$domain.

; TXT Records (SPF)
@       IN  TXT "v=spf1 a mx ip4:$ip ~all"
_dmarc  IN  TXT "v=DMARC1; p=none; rua=mailto:postmaster@$domain"

; Additional records
localhost   IN  A   127.0.0.1
EOF

    # Set proper permissions
    sudo chown bind:bind "$zone_file"
    echo -e "${GREEN}Zone file created: $zone_file${NC}"
    log_message "Created zone file for domain: $domain"
}

# Function to add zone to named.conf.local
add_zone_to_config() {
    local domain=$1
    local zone_file="$ZONES_DIR/$domain.zone"
    
    # Check if zone already exists in config
    if grep -q "zone \"$domain\"" "$NAMED_CONF" 2>/dev/null; then
        echo -e "${RED}Zone already exists in configuration${NC}"
        return 1
    fi
    
    # Backup config before modifying
    sudo cp "$NAMED_CONF" "${NAMED_CONF}.backup" 2>/dev/null || true
    
    # Add zone configuration
    cat >> "$NAMED_CONF" << EOF

zone "$domain" {
    type master;
    file "$zone_file";
    allow-transfer { none; };  # Update with slave IPs if needed
    allow-query { any; };
};
EOF

    echo -e "${GREEN}Zone added to named.conf.local${NC}"
    log_message "Added zone to config: $domain"
    return 0
}

# Main script
main() {
    echo -e "${GREEN}========================================${NC}"
    echo -e "${GREEN}   BIND DNS Domain Creation Script     ${NC}"
    echo -e "${GREEN}   Fixed Version - v2.0                ${NC}"
    echo -e "${GREEN}========================================${NC}"
    echo -e "${BLUE}Script location: $SCRIPT_DIR/$SCRIPT_NAME${NC}"
    echo ""
    
    check_root
    check_bind
    create_zone_directory
    
    # Get domain name
    while true; do
        read -p "Enter domain name (e.g., example.com): " domain
        validate_domain "$domain" && break
    done
    
    # Check if domain already exists
    if [ -f "$ZONES_DIR/$domain.zone" ]; then
        echo -e "${RED}Domain zone file already exists!${NC}"
        read -p "Do you want to continue? (y/n): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
    
    # Get IP address
    while true; do
        read -p "Enter server IP address: " ip
        validate_ip "$ip" && break
    done
    
    # Get SOA (Master DNS)
    read -p "Enter SOA (Primary Nameserver, e.g., ns1.example.com) [Default: $(hostname -f)]: " soa
    if [ -z "$soa" ]; then
        soa=$(hostname -f)
    fi
    
    # Get Nameservers
    echo -e "${YELLOW}Note: For nameservers in the same domain (e.g., ns1.$domain),"
    echo "they will automatically get A records pointing to your server IP${NC}"
    echo ""
    
    read -p "Enter First Nameserver (NS1, e.g., ns1.$domain or external NS): " ns1
    while [ -z "$ns1" ]; do
        read -p "First Nameserver is required: " ns1
    done
    
    read -p "Enter Second Nameserver (NS2, e.g., ns2.$domain or external NS): " ns2
    while [ -z "$ns2" ]; do
        read -p "Second Nameserver is required: " ns2
    done
    
    # Display summary
    echo ""
    echo -e "${YELLOW}Domain Summary:${NC}"
    echo "Domain: $domain"
    echo "IP Address: $ip"
    echo "SOA: $soa"
    echo "Nameserver 1: $ns1"
    echo "Nameserver 2: $ns2"
    echo ""
    read -p "Create this domain? (y/n): " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo -e "${RED}Operation cancelled${NC}"
        exit 1
    fi
    
    # Create zone file
    create_zone_file "$domain" "$ip" "$ns1" "$ns2" "$soa"
    
    # Add to configuration
    if add_zone_to_config "$domain"; then
        echo -e "${GREEN}Domain added successfully!${NC}"
    else
        echo -e "${RED}Failed to add domain to configuration${NC}"
        exit 1
    fi
    
    # Test configuration
    echo -e "${YELLOW}Testing BIND configuration...${NC}"
    if sudo named-checkconf; then
        echo -e "${GREEN}Configuration syntax OK${NC}"
    else
        echo -e "${RED}Configuration error!${NC}"
        echo "Please check the configuration"
        log_message "ERROR: Configuration test failed for domain $domain"
        exit 1
    fi
    
    # Test zone file
    echo -e "${YELLOW}Testing zone file...${NC}"
    if sudo named-checkzone "$domain" "$ZONES_DIR/$domain.zone"; then
        echo -e "${GREEN}Zone file syntax OK${NC}"
    else
        echo -e "${RED}Zone file error!${NC}"
        echo -e "${YELLOW}Attempting to fix common issues...${NC}"
        
        # Show the zone file for debugging
        echo -e "${BLUE}Zone file content:${NC}"
        cat "$ZONES_DIR/$domain.zone"
        
        log_message "ERROR: Zone file test failed for domain $domain"
        exit 1
    fi
    
    # Restart BIND
    echo -e "${YELLOW}Restarting BIND9...${NC}"
    if sudo systemctl restart bind9; then
        echo -e "${GREEN}BIND9 restarted successfully${NC}"
        log_message "Domain $domain created and BIND restarted"
    else
        echo -e "${RED}Failed to restart BIND9${NC}"
        log_message "ERROR: Failed to restart BIND after creating $domain"
        exit 1
    fi
    
    echo ""
    echo -e "${GREEN}========================================${NC}"
    echo -e "${GREEN}Domain created successfully!${NC}"
    echo -e "${GREEN}========================================${NC}"
    echo "Zone file: $ZONES_DIR/$domain.zone"
    echo "Log file: $LOG_FILE"
    echo ""
    echo -e "${YELLOW}To test DNS resolution:${NC}"
    echo "dig @localhost $domain"
    echo "dig @localhost $domain NS"
    echo "dig @localhost $domain MX"
    echo ""
    echo -e "${YELLOW}To manage DNS records:${NC}"
    echo "sudo $SCRIPT_DIR/dns_manage_records.sh"
}

# Run main function
main
