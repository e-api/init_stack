#!/bin/bash

# DNS Record Management Script for BIND9
# Fixed version - proper whitespace handling and record deletion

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
TEMP_DIR="/tmp/dns_management"

# Logging function
log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# Function to check if running as root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}ERROR: This script must be run as root (use sudo)${NC}"
        echo -e "${YELLOW}Try: sudo $SCRIPT_NAME${NC}"
        exit 1
    fi
}

# Function to check BIND
check_bind() {
    if ! command -v named &> /dev/null; then
        echo -e "${RED}BIND9 is not installed${NC}"
        echo -e "${YELLOW}Please run dns_create_domain.sh first or install BIND9${NC}"
        exit 1
    fi
    
    if [ ! -d "$ZONES_DIR" ]; then
        echo -e "${RED}Zones directory not found. Please create a domain first.${NC}"
        exit 1
    fi
}

# Function to list available domains
list_domains() {
    echo -e "${BLUE}Available domains:${NC}"
    local domains=()
    
    if [ -d "$ZONES_DIR" ]; then
        while IFS= read -r file; do
            if [ -f "$file" ]; then
                domain=$(basename "$file" .zone)
                domains+=("$domain")
            fi
        done < <(find "$ZONES_DIR" -maxdepth 1 -name "*.zone" -type f 2>/dev/null | sort)
    fi
    
    if [ ${#domains[@]} -eq 0 ]; then
        echo -e "${RED}No domains found in $ZONES_DIR${NC}"
        echo -e "${YELLOW}Please create a domain first using dns_create_domain.sh${NC}"
        return 1
    fi
    
    local i=1
    for domain in "${domains[@]}"; do
        echo "$i) $domain"
        ((i++))
    done
    echo ""
    
    # Return domains array as string
    echo "${domains[@]}"
    return 0
}

# Function to select domain
select_domain() {
    echo -e "${BLUE}Select a domain:${NC}"
    
    # Get domains list
    local domains=()
    if [ -d "$ZONES_DIR" ]; then
        for file in "$ZONES_DIR"/*.zone; do
            if [ -f "$file" ]; then
                domain_name=$(basename "$file" .zone)
                domains+=("$domain_name")
            fi
        done
    fi
    
    if [ ${#domains[@]} -eq 0 ]; then
        echo -e "${RED}No domains found!${NC}"
        return 1
    fi
    
    # Display numbered list
    for i in "${!domains[@]}"; do
        echo "$((i+1))) ${domains[$i]}"
    done
    
    echo ""
    read -p "Enter domain number or name: " selection
    
    # Check if selection is a number
    if [[ "$selection" =~ ^[0-9]+$ ]]; then
        local index=$((selection-1))
        if [ $index -ge 0 ] && [ $index -lt ${#domains[@]} ]; then
            selected_domain="${domains[$index]}"
        else
            echo -e "${RED}Invalid selection number${NC}"
            return 1
        fi
    else
        # Treat as domain name
        selected_domain="$selection"
        # Verify domain exists
        if [ ! -f "$ZONES_DIR/$selected_domain.zone" ]; then
            echo -e "${RED}Domain '$selected_domain' not found${NC}"
            return 1
        fi
    fi
    
    zone_file="$ZONES_DIR/$selected_domain.zone"
    echo -e "${GREEN}Selected domain: $selected_domain${NC}"
    echo ""
    return 0
}

# Function to add A record (FIXED - no tabs)
add_a_record() {
    local zone_file=$1
    local name=$2
    local ip=$3
    local ttl=$4
    
    # Create backup
    sudo cp "$zone_file" "$zone_file.backup.$(date +%Y%m%d%H%M%S)"
    
    # Remove any existing record first (using flexible whitespace matching)
    sudo sed -i "/^$name[[:space:]]\+IN[[:space:]]\+A[[:space:]]\+/d" "$zone_file"
    
    # Add new record
    if [ "$name" == "@" ]; then
        echo "@       IN      A       $ip" | sudo tee -a "$zone_file" > /dev/null
    else
        echo "$name   IN      A       $ip" | sudo tee -a "$zone_file" > /dev/null
    fi
    
    echo -e "${GREEN}A record added: $name -> $ip${NC}"
    log_message "Added A record: $name -> $ip in $(basename $zone_file)"
}

# Function to add CNAME record (FIXED)
add_cname_record() {
    local zone_file=$1
    local name=$2
    local target=$3
    local ttl=$4
    
    # Create backup
    sudo cp "$zone_file" "$zone_file.backup.$(date +%Y%m%d%H%M%S)"
    
    # Remove any existing record first
    sudo sed -i "/^$name[[:space:]]\+IN[[:space:]]\+CNAME[[:space:]]\+/d" "$zone_file"
    
    # Add new record
    echo "$name   IN      CNAME   $target" | sudo tee -a "$zone_file" > /dev/null
    
    echo -e "${GREEN}CNAME record added: $name -> $target${NC}"
    log_message "Added CNAME record: $name -> $target in $(basename $zone_file)"
}

# Function to add MX record (FIXED)
add_mx_record() {
    local zone_file=$1
    local priority=$2
    local mail_server=$3
    local ttl=$4
    
    # Create backup
    sudo cp "$zone_file" "$zone_file.backup.$(date +%Y%m%d%H%M%S)"
    
    # Remove any existing MX record for @
    sudo sed -i "/^@[[:space:]]\+IN[[:space:]]\+MX[[:space:]]\+/d" "$zone_file"
    
    # Add new MX record
    echo "@       IN      MX      $priority      $mail_server" | sudo tee -a "$zone_file" > /dev/null
    
    echo -e "${GREEN}MX record added: priority $priority -> $mail_server${NC}"
    log_message "Added MX record: priority $priority -> $mail_server in $(basename $zone_file)"
}

# Function to add TXT record (FIXED)
add_txt_record() {
    local zone_file=$1
    local name=$2
    local text=$3
    local ttl=$4
    
    # Create backup
    sudo cp "$zone_file" "$zone_file.backup.$(date +%Y%m%d%H%M%S)"
    
    # Remove any existing TXT record for this name
    sudo sed -i "/^$name[[:space:]]\+IN[[:space:]]\+TXT[[:space:]]\+/d" "$zone_file"
    
    # Add new TXT record
    echo "$name   IN      TXT     \"$text\"" | sudo tee -a "$zone_file" > /dev/null
    
    echo -e "${GREEN}TXT record added: $name = \"$text\"${NC}"
    log_message "Added TXT record: $name = \"$text\" in $(basename $zone_file)"
}

# Function to update serial number
update_serial() {
    local zone_file=$1
    local new_serial=$(date +%Y%m%d%H)
    
    # Update serial number in SOA record
    sudo sed -i "s/\([0-9]\{10\}\)/$new_serial/" "$zone_file"
    echo -e "${GREEN}Serial number updated to: $new_serial${NC}"
    log_message "Updated serial number to $new_serial in $(basename $zone_file)"
}

# Function to delete record (FIXED - works with spaces, tabs, and mixed whitespace)
delete_record() {
    local zone_file=$1
    local record_name=$2
    local record_type=$3
    
    echo -e "${YELLOW}Searching for record: $record_name (type: $record_type)${NC}"
    
    # Create backup
    local backup_file="$zone_file.backup.$(date +%Y%m%d%H%M%S)"
    sudo cp "$zone_file" "$backup_file"
    
    # Check if record exists (flexible whitespace matching)
    if grep -q "^$record_name[[:space:]]\+IN[[:space:]]\+$record_type[[:space:]]\+" "$zone_file"; then
        # Delete the record
        sudo sed -i "/^$record_name[[:space:]]\+IN[[:space:]]\+$record_type[[:space:]]\+/d" "$zone_file"
        echo -e "${GREEN}Record deleted successfully${NC}"
        log_message "Deleted record: $record_name (type: $record_type) from $(basename $zone_file)"
        return 0
    else
        # Try alternative pattern (without IN keyword)
        if grep -q "^$record_name[[:space:]]\+$record_type[[:space:]]\+" "$zone_file"; then
            sudo sed -i "/^$record_name[[:space:]]\+$record_type[[:space:]]\+/d" "$zone_file"
            echo -e "${GREEN}Record deleted successfully${NC}"
            log_message "Deleted record: $record_name (type: $record_type) from $(basename $zone_file)"
            return 0
        else
            echo -e "${RED}Record not found${NC}"
            echo -e "${YELLOW}Available records with name '$record_name':${NC}"
            grep "^$record_name" "$zone_file" || echo "No matching records found"
            return 1
        fi
    fi
}

# Function to list records (FIXED - shows clean output)
list_records() {
    local zone_file=$1
    local domain=$2
    
    if [ ! -f "$zone_file" ]; then
        echo -e "${RED}Zone file not found: $zone_file${NC}"
        return 1
    fi
    
    echo -e "${BLUE}========================================${NC}"
    echo -e "${BLUE}DNS Records for $domain${NC}"
    echo -e "${BLUE}========================================${NC}"
    echo ""
    
    # Display all records except comments and empty lines
    echo -e "${YELLOW}Records:${NC}"
    echo "----------------------------------------"
    
    local line_num=0
    while IFS= read -r line; do
        # Skip comments and empty lines
        if [[ ! "$line" =~ ^\; ]] && [[ ! -z "$line" ]]; then
            echo "$line"
            ((line_num++))
        fi
    done < "$zone_file"
    
    if [ $line_num -eq 0 ]; then
        echo "No records found"
    fi
    echo "----------------------------------------"
    echo "Total records: $line_num"
    echo ""
    
    return 0
}

# Function to reload BIND
reload_bind() {
    echo -e "${YELLOW}Reloading BIND...${NC}"
    
    # Test configuration before reload
    if ! sudo named-checkconf; then
        echo -e "${RED}BIND configuration has errors! Not reloading.${NC}"
        log_message "ERROR: BIND configuration test failed"
        return 1
    fi
    
    # Test zone file
    if ! sudo named-checkzone "$selected_domain" "$zone_file"; then
        echo -e "${RED}Zone file has errors! Not reloading.${NC}"
        log_message "ERROR: Zone file test failed for $selected_domain"
        return 1
    fi
    
    # Reload BIND
    if sudo systemctl reload bind9 2>/dev/null || sudo rndc reload 2>/dev/null; then
        echo -e "${GREEN}BIND reloaded successfully${NC}"
        log_message "BIND reloaded successfully"
        return 0
    else
        echo -e "${RED}Failed to reload BIND${NC}"
        echo -e "${YELLOW}Attempting to restart BIND...${NC}"
        if sudo systemctl restart bind9; then
            echo -e "${GREEN}BIND restarted successfully${NC}"
            log_message "BIND restarted successfully"
            return 0
        else
            echo -e "${RED}Failed to restart BIND. Please check manually.${NC}"
            log_message "ERROR: Failed to reload/restart BIND"
            return 1
        fi
    fi
}

# Function to clean up zone file (remove duplicate entries, sort)
cleanup_zone_file() {
    local zone_file=$1
    
    echo -e "${YELLOW}Cleaning up zone file...${NC}"
    
    # Create backup
    sudo cp "$zone_file" "$zone_file.cleanup.backup"
    
    # Remove duplicate lines (keeping first occurrence)
    sudo awk '!seen[$0]++' "$zone_file" > "$zone_file.tmp"
    sudo mv "$zone_file.tmp" "$zone_file"
    
    echo -e "${GREEN}Zone file cleaned up${NC}"
}

# Add record menu
add_record_menu() {
    local record_type=$1
    
    echo -e "${BLUE}Adding $record_type record for domain: $selected_domain${NC}"
    echo ""
    
    case $record_type in
        "A")
            read -p "Enter record name (e.g., www, @ for root, or subdomain): " name
            read -p "Enter IP address: " ip
            
            if [ -z "$name" ] || [ -z "$ip" ]; then
                echo -e "${RED}Name and IP are required${NC}"
                read -p "Press Enter to continue..."
                return 1
            fi
            
            add_a_record "$zone_file" "$name" "$ip" ""
            update_serial "$zone_file"
            cleanup_zone_file "$zone_file"
            reload_bind
            ;;
        "CNAME")
            read -p "Enter record name (e.g., www, ftp): " name
            read -p "Enter target domain (e.g., @ or domain.com): " target
            
            if [ -z "$name" ] || [ -z "$target" ]; then
                echo -e "${RED}Name and target are required${NC}"
                read -p "Press Enter to continue..."
                return 1
            fi
            
            add_cname_record "$zone_file" "$name" "$target" ""
            update_serial "$zone_file"
            cleanup_zone_file "$zone_file"
            reload_bind
            ;;
        "MX")
            read -p "Enter priority (0-100, lower is higher priority): " priority
            read -p "Enter mail server (e.g., mail.domain.com): " mail_server
            
            if [ -z "$priority" ] || [ -z "$mail_server" ]; then
                echo -e "${RED}Priority and mail server are required${NC}"
                read -p "Press Enter to continue..."
                return 1
            fi
            
            add_mx_record "$zone_file" "$priority" "$mail_server" ""
            update_serial "$zone_file"
            cleanup_zone_file "$zone_file"
            reload_bind
            ;;
        "TXT")
            read -p "Enter record name (e.g., @, _dmarc, default._domainkey): " name
            read -p "Enter TXT value: " text
            
            if [ -z "$name" ] || [ -z "$text" ]; then
                echo -e "${RED}Name and text value are required${NC}"
                read -p "Press Enter to continue..."
                return 1
            fi
            
            add_txt_record "$zone_file" "$name" "$text" ""
            update_serial "$zone_file"
            cleanup_zone_file "$zone_file"
            reload_bind
            ;;
    esac
    
    echo -e "${GREEN}Operation completed!${NC}"
    echo ""
    read -p "Press Enter to continue..."
}

# Delete record menu
delete_record_menu() {
    echo -e "${BLUE}Deleting DNS Record for domain: $selected_domain${NC}"
    echo ""
    
    # Show current records
    list_records "$zone_file" "$selected_domain"
    
    read -p "Enter record name to delete (e.g., www, mail, test1): " record_name
    read -p "Enter record type (A, CNAME, MX, TXT): " record_type
    
    if [ -z "$record_name" ] || [ -z "$record_type" ]; then
        echo -e "${RED}Record name and type are required${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi
    
    # Show the specific record to be deleted
    echo -e "${YELLOW}Record to delete:${NC}"
    grep "^$record_name[[:space:]]" "$zone_file" | grep -i "$record_type" || echo "Record not found"
    echo ""
    
    # Confirm deletion
    read -p "Are you sure you want to delete this record? (y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        if delete_record "$zone_file" "$record_name" "${record_type^^}"; then
            update_serial "$zone_file"
            cleanup_zone_file "$zone_file"
            reload_bind
        fi
    else
        echo -e "${YELLOW}Deletion cancelled${NC}"
    fi
    
    echo ""
    read -p "Press Enter to continue..."
}

# Main menu
main_menu() {
    while true; do
        echo -e "${GREEN}========================================${NC}"
        echo -e "${GREEN}   DNS Record Management Script       ${NC}"
        echo -e "${GREEN}   Fixed Version - v3.0               ${NC}"
        echo -e "${GREEN}========================================${NC}"
        echo -e "${BLUE}Script location: $SCRIPT_DIR/$SCRIPT_NAME${NC}"
        echo -e "${BLUE}Log file: $LOG_FILE${NC}"
        echo ""
        echo "1. List all domains"
        echo "2. List records for a domain"
        echo "3. Add A record"
        echo "4. Add CNAME record"
        echo "5. Add MX record"
        echo "6. Add TXT record"
        echo "7. Delete a record"
        echo "8. Cleanup zone file (remove duplicates)"
        echo "9. Reload BIND (apply changes)"
        echo "10. Exit"
        echo -e "${GREEN}========================================${NC}"
        read -p "Select option [1-10]: " option
        
        case $option in
            1)
                list_domains
                echo ""
                read -p "Press Enter to continue..."
                ;;
            2)
                if select_domain; then
                    list_records "$zone_file" "$selected_domain"
                fi
                echo ""
                read -p "Press Enter to continue..."
                ;;
            3)
                if select_domain; then
                    add_record_menu "A"
                fi
                ;;
            4)
                if select_domain; then
                    add_record_menu "CNAME"
                fi
                ;;
            5)
                if select_domain; then
                    add_record_menu "MX"
                fi
                ;;
            6)
                if select_domain; then
                    add_record_menu "TXT"
                fi
                ;;
            7)
                if select_domain; then
                    delete_record_menu
                fi
                ;;
            8)
                if select_domain; then
                    cleanup_zone_file "$zone_file"
                    echo -e "${GREEN}Cleanup completed${NC}"
                fi
                echo ""
                read -p "Press Enter to continue..."
                ;;
            9)
                if [ ! -z "$selected_domain" ] && [ -f "$zone_file" ]; then
                    reload_bind
                else
                    echo -e "${YELLOW}Please select a domain first by using option 2, 3, 4, 5, 6, or 7${NC}"
                fi
                echo ""
                read -p "Press Enter to continue..."
                ;;
            10)
                echo -e "${GREEN}Goodbye!${NC}"
                exit 0
                ;;
            *)
                echo -e "${RED}Invalid option${NC}"
                echo ""
                read -p "Press Enter to continue..."
                ;;
        esac
        
        echo ""
    done
}

# Create temp directory
mkdir -p "$TEMP_DIR"

# Check prerequisites
check_root
check_bind

# Start main menu
main_menu
