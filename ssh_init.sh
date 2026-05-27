#!/bin/bash

# SSH Configuration Script for Debian 13
# Fixed version with proper Fail2ban configuration validation

set -e  # Exit immediately if a command exits with a non-zero status

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
NC='\033[0m' # No Color

echo -e "${YELLOW}=== SSH Configuration Script for Debian 13 ===${NC}"
echo ""

# Check if running as root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}This script must be run as root${NC}" 
   exit 1
fi

# Configuration variables
SSH_PORT=22000
SSHD_CONFIG="/etc/ssh/sshd_config"
BACKUP_DIR="/etc/ssh/backup"
FAIL2BAN_JAIL_LOCAL="/etc/fail2ban/jail.local"
FAIL2BAN_JAIL_CONF="/etc/fail2ban/jail.conf"
FAIL2BAN_FILTER_DIR="/etc/fail2ban/filter.d"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

# Check if this is a re-run
RE_RUN=false
if [ -f "$BACKUP_DIR/.last_run" ]; then
    RE_RUN=true
    LAST_RUN=$(cat "$BACKUP_DIR/.last_run")
    echo -e "${MAGENTA}Detected previous run at: $LAST_RUN${NC}"
    echo -e "${MAGENTA}Running in update mode - preserving existing configurations${NC}"
    echo ""
fi

echo -e "${GREEN}[1/8] Creating backup of current configuration...${NC}"
mkdir -p "$BACKUP_DIR"

# Backup SSH config
cp "$SSHD_CONFIG" "$BACKUP_DIR/sshd_config.backup_$TIMESTAMP"

# Backup Fail2ban config if exists
if [ -f "$FAIL2BAN_JAIL_LOCAL" ]; then
    cp "$FAIL2BAN_JAIL_LOCAL" "$BACKUP_DIR/jail.local.backup_$TIMESTAMP"
    echo "Backup of jail.local saved"
fi

# Save timestamp of this run
echo "$TIMESTAMP" > "$BACKUP_DIR/.last_run"
echo "Backups saved to: $BACKUP_DIR/ (timestamp: $TIMESTAMP)"

echo -e "${GREEN}[2/8] Setting up SSH key authentication...${NC}"

# Create .ssh directory for root
mkdir -p /root/.ssh
chmod 700 /root/.ssh

# Create authorized_keys file if it doesn't exist
touch /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

# Function to import SSH public key
import_ssh_key() {
    echo -e "${BLUE}How would you like to import your SSH public key?${NC}"
    echo "1) Paste the public key directly"
    echo "2) Provide the path to a public key file on the server"
    echo "3) Fetch from GitHub (if your key is on GitHub)"
    echo "4) Skip (I'll add it manually later)"
    echo ""
    read -p "Select an option (1-4): " import_option
    
    case $import_option in
        1)
            echo -e "${YELLOW}Please paste your SSH public key (starts with ssh-rsa, ssh-ed25519, ecdsa-sha2-nistp256, etc.):${NC}"
            read -r public_key
            
            if [[ $public_key =~ ^(ssh-rsa|ssh-ed25519|ecdsa-sha2-nistp256|ssh-dss|sk-ssh-ed25519|sk-ecdsa-sha2-nistp256)[[:space:]] ]]; then
                if grep -qF "$public_key" /root/.ssh/authorized_keys; then
                    echo -e "${YELLOW}This key already exists in authorized_keys${NC}"
                else
                    echo "$public_key" >> /root/.ssh/authorized_keys
                    echo -e "${GREEN}Public key imported successfully!${NC}"
                fi
            else
                echo -e "${RED}Invalid public key format.${NC}"
                return 1
            fi
            ;;
        2)
            read -p "Enter the path to the public key file: " key_path
            if [[ -f "$key_path" ]]; then
                while IFS= read -r line; do
                    if [[ -n "$line" ]] && ! grep -qF "$line" /root/.ssh/authorized_keys; then
                        echo "$line" >> /root/.ssh/authorized_keys
                    fi
                done < "$key_path"
                echo -e "${GREEN}Public keys imported successfully!${NC}"
            else
                echo -e "${RED}File not found: $key_path${NC}"
                return 1
            fi
            ;;
        3)
            read -p "Enter your GitHub username: " github_user
            echo -e "${YELLOW}Fetching SSH keys from GitHub for user: $github_user...${NC}"
            
            github_keys=$(curl -s "https://github.com/${github_user}.keys" 2>/dev/null)
            
            if [[ -n "$github_keys" ]]; then
                new_keys=0
                while IFS= read -r line; do
                    if [[ -n "$line" ]] && ! grep -qF "$line" /root/.ssh/authorized_keys; then
                        echo "$line" >> /root/.ssh/authorized_keys
                        ((new_keys++))
                    fi
                done <<< "$github_keys"
                echo -e "${GREEN}Imported $new_keys new key(s) from GitHub${NC}"
            else
                echo -e "${RED}No keys found for GitHub user: $github_user${NC}"
                return 1
            fi
            ;;
        4)
            echo -e "${YELLOW}Skipping key import.${NC}"
            ;;
        *)
            echo -e "${RED}Invalid option selected.${NC}"
            return 1
            ;;
    esac
}

# Check existing keys
existing_keys=$(grep -c '^' /root/.ssh/authorized_keys 2>/dev/null || echo 0)

if [[ $existing_keys -gt 0 ]]; then
    echo -e "${GREEN}Found $existing_keys SSH key(s) in authorized_keys${NC}"
    echo ""
    echo -e "${BLUE}Existing keys:${NC}"
    while IFS= read -r line; do
        if [[ -n "$line" ]]; then
            echo "  • ${line:0:60}..."
        fi
    done < /root/.ssh/authorized_keys
    
    if [[ "$RE_RUN" == false ]]; then
        echo ""
        read -p "Do you want to add more keys? (y/N): " -n 1 -r add_more
        echo
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            import_ssh_key
        fi
    fi
else
    echo -e "${RED}No SSH keys found in authorized_keys!${NC}"
    echo -e "${YELLOW}You must add at least one SSH public key for root access.${NC}"
    
    while true; do
        if import_ssh_key; then
            break
        else
            echo -e "${YELLOW}Let's try again...${NC}"
        fi
    done
fi

# Verify keys are present
if [[ ! -s /root/.ssh/authorized_keys ]]; then
    echo -e "${RED}Warning: No SSH keys configured!${NC}"
    read -p "Continue anyway? This is dangerous (yes/NO): " confirm
    if [[ "$confirm" != "yes" ]]; then
        echo -e "${RED}Aborting.${NC}"
        exit 1
    fi
fi

echo -e "${GREEN}[3/8] Configuring firewall...${NC}"

# Function to detect and configure firewall
configure_firewall() {
    local port="$1"
    local old_port="$2"
    
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        echo -e "${BLUE}Detected UFW firewall${NC}"
        
        if ufw status 2>/dev/null | grep -q "$port/tcp"; then
            echo -e "${YELLOW}Port $port/tcp is already allowed in UFW${NC}"
        else
            echo -e "${YELLOW}Adding UFW rule for port $port/tcp...${NC}"
            ufw allow "$port/tcp" comment "SSH custom port"
            echo -e "${GREEN}Rule added${NC}"
        fi
        
        echo -e "${GREEN}Current UFW rules:${NC}"
        ufw status numbered 2>/dev/null || ufw status
        
    elif command -v nft >/dev/null 2>&1 && nft list tables 2>/dev/null | grep -q "inet"; then
        echo -e "${BLUE}Detected nftables firewall${NC}"
        
        if nft list ruleset 2>/dev/null | grep -q "dport $port"; then
            echo -e "${YELLOW}Port $port is already allowed in nftables${NC}"
        else
            echo -e "${YELLOW}Adding nftables rule for port $port/tcp...${NC}"
            nft add rule inet filter input tcp dport "$port" ct state new,established accept 2>/dev/null || \
            nft add rule inet filter input tcp dport "$port" accept
            echo -e "${GREEN}Rule added${NC}"
            
            if [ -d "/etc/nftables" ]; then
                nft list ruleset > /etc/nftables/ruleset.conf 2>/dev/null || true
            fi
        fi
        
    elif command -v iptables >/dev/null 2>&1; then
        echo -e "${BLUE}Detected iptables${NC}"
        
        if iptables -L INPUT -n 2>/dev/null | grep -q "dpt:$port"; then
            echo -e "${YELLOW}Port $port is already allowed in iptables${NC}"
        else
            echo -e "${YELLOW}Adding iptables rule for port $port/tcp...${NC}"
            iptables -I INPUT -p tcp --dport "$port" -m state --state NEW,ESTABLISHED -j ACCEPT 2>/dev/null || \
            iptables -I INPUT -p tcp --dport "$port" -j ACCEPT
            echo -e "${GREEN}Rule added${NC}"
            
            if command -v iptables-save >/dev/null 2>&1; then
                if [ -d "/etc/iptables" ]; then
                    iptables-save > /etc/iptables/rules.v4
                fi
            fi
        fi
        
    else
        echo -e "${YELLOW}No active firewall detected${NC}"
        
        if [[ "$RE_RUN" == false ]]; then
            read -p "Install and configure UFW? (y/N): " -n 1 -r install_ufw
            echo
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                apt-get update -qq
                apt-get install -y ufw
                
                ufw allow "$port/tcp" comment "SSH custom port"
                if [[ -n "$old_port" ]] && [[ "$old_port" != "$port" ]]; then
                    ufw allow "$old_port/tcp" comment "SSH current port (temporary)"
                fi
                
                echo "y" | ufw enable
                echo -e "${GREEN}UFW installed and configured!${NC}"
                ufw status verbose
            fi
        fi
    fi
}

# Get current SSH port
OLD_SSH_PORT=""
if systemctl is-active --quiet sshd 2>/dev/null; then
    OLD_SSH_PORT=$(sshd -T 2>/dev/null | grep "^port " | awk '{print $2}')
fi

if [[ -z "$OLD_SSH_PORT" ]]; then
    OLD_SSH_PORT=$(grep -E "^Port\s+" /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}')
fi

[[ -z "$OLD_SSH_PORT" ]] && OLD_SSH_PORT="22"

echo -e "${YELLOW}Current SSH port: $OLD_SSH_PORT${NC}"
configure_firewall "$SSH_PORT" "$OLD_SSH_PORT"

echo -e "${GREEN}[4/8] Managing Fail2ban protection...${NC}"

# Function to validate and fix Fail2ban configuration
validate_fail2ban_config() {
    echo -e "${YELLOW}Validating Fail2ban configuration...${NC}"
    
    # Test the configuration
    if fail2ban-server -t 2>&1; then
        echo -e "${GREEN}Fail2ban configuration is valid!${NC}"
        return 0
    else
        echo -e "${RED}Fail2ban configuration has errors. Checking details...${NC}"
        fail2ban-server -t 2>&1 | grep -i error || true
        return 1
    fi
}

# Function to setup or update Fail2ban
manage_fail2ban() {
    local port="$1"
    
    # Check if Fail2ban is installed
    FAIL2BAN_INSTALLED=false
    if command -v fail2ban-client >/dev/null 2>&1; then
        FAIL2BAN_INSTALLED=true
        echo -e "${GREEN}Fail2ban is installed${NC}"
        
        # Check if running
        if systemctl is-active --quiet fail2ban 2>/dev/null; then
            echo -e "${GREEN}Fail2ban service is running${NC}"
        else
            echo -e "${RED}Fail2ban service is not running${NC}"
            
            # Check for errors
            echo -e "${YELLOW}Checking Fail2ban logs for errors...${NC}"
            journalctl -u fail2ban --no-pager -n 20 2>/dev/null || true
            echo ""
        fi
        
        # Show current jails
        echo -e "${CYAN}Current SSH-related jails:${NC}"
        if fail2ban-client status 2>/dev/null | grep -q "Jail list"; then
            fail2ban-client status 2>/dev/null | grep "Jail list"
        else
            echo "  Fail2ban service not accessible"
        fi
        
    else
        echo -e "${YELLOW}Fail2ban is not installed${NC}"
        
        if [[ "$RE_RUN" == false ]]; then
            read -p "Install Fail2ban? (Y/n): " -n 1 -r install_fail2ban
            echo
            if [[ ! $REPLY =~ ^[Nn]$ ]]; then
                echo -e "${YELLOW}Installing Fail2ban...${NC}"
                apt-get update -qq
                apt-get install -y fail2ban
                FAIL2BAN_INSTALLED=true
                echo -e "${GREEN}Fail2ban installed!${NC}"
            else
                echo -e "${YELLOW}Skipping Fail2ban installation${NC}"
                return
            fi
        else
            return
        fi
    fi
    
    if [[ "$FAIL2BAN_INSTALLED" == true ]]; then
        
        # First, check if default jail.conf exists and is valid
        if [ ! -f "$FAIL2BAN_JAIL_CONF" ]; then
            echo -e "${RED}Warning: Default jail.conf not found! Reinstalling Fail2ban...${NC}"
            apt-get install --reinstall -y fail2ban
        fi
        
        # Backup existing configuration
        if [ -f "$FAIL2BAN_JAIL_LOCAL" ]; then
            cp "$FAIL2BAN_JAIL_LOCAL" "$BACKUP_DIR/jail.local.backup_$TIMESTAMP"
            echo -e "${YELLOW}Backed up existing jail.local${NC}"
        fi
        
        # Create a clean, minimal Fail2ban configuration
        echo -e "${YELLOW}Creating Fail2ban configuration for SSH on port $port...${NC}"
        
        # Start with a minimal configuration to avoid syntax errors
        cat > "$FAIL2BAN_JAIL_LOCAL" << EOF
# Fail2ban Configuration for SSH Protection
# Last updated: $(date)

[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
ignoreip = 127.0.0.1/8 ::1
banaction = iptables-multiport
banaction_allports = iptables-allports

[sshd]
enabled = true
port = $port
backend = systemd
maxretry = 3
bantime = 2h
findtime = 10m

[recidive]
enabled = true
logpath = /var/log/fail2ban.log
banaction = iptables-allports
bantime = 1w
findtime = 1d
maxretry = 3
EOF

        # Create custom filter only if it doesn't exist
        if [ ! -f "$FAIL2BAN_FILTER_DIR/sshd-custom.conf" ]; then
            cat > "$FAIL2BAN_FILTER_DIR/sshd-custom.conf" << 'EOF'
[Definition]
failregex = ^%(__prefix_line)s(?:error: PAM: )?[aA]uthentication (?:failure|error|failed) for .* from <HOST>\s*$
            ^%(__prefix_line)sFailed (?:password|publickey) for .* from <HOST>(?: port \d*)?(?: ssh\d*)?\s*$
            ^%(__prefix_line)s[iI](?:llegal|nvalid) user .* from <HOST>\s*$
            ^%(__prefix_line)sConnection closed by .* from <HOST> .*\[preauth\]\s*$
            ^%(__prefix_line)sUnable to negotiate with <HOST> port \d+: no matching key exchange method found\s*$
ignoreregex =
EOF
        fi

        # Test configuration before restarting
        echo -e "${YELLOW}Testing Fail2ban configuration...${NC}"
        if fail2ban-server -t 2>&1; then
            echo -e "${GREEN}Configuration test passed!${NC}"
            
            # Stop Fail2ban first if running
            systemctl stop fail2ban 2>/dev/null || true
            sleep 2
            
            # Start Fail2ban
            echo -e "${YELLOW}Starting Fail2ban...${NC}"
            systemctl start fail2ban
            
            # Check if it started successfully
            sleep 2
            if systemctl is-active --quiet fail2ban; then
                echo -e "${GREEN}Fail2ban started successfully!${NC}"
                systemctl enable fail2ban 2>/dev/null
                
                # Show status
                echo ""
                echo -e "${CYAN}Fail2ban Status:${NC}"
                fail2ban-client status 2>/dev/null
                echo ""
                
                if fail2ban-client status sshd 2>/dev/null | grep -q "Status for the jail"; then
                    echo -e "${CYAN}SSH Jail Status:${NC}"
                    fail2ban-client status sshd
                fi
            else
                echo -e "${RED}Fail2ban failed to start!${NC}"
                echo -e "${YELLOW}Checking logs...${NC}"
                journalctl -u fail2ban --no-pager -n 30 2>/dev/null || true
                echo ""
                echo -e "${YELLOW}You may need to check:${NC}"
                echo "  1. journalctl -u fail2ban -f"
                echo "  2. /var/log/fail2ban.log"
                echo "  3. fail2ban-server -t"
            fi
        else
            echo -e "${RED}Configuration test failed!${NC}"
            echo -e "${YELLOW}Reverting to backup...${NC}"
            if [ -f "$BACKUP_DIR/jail.local.backup_$TIMESTAMP" ]; then
                cp "$BACKUP_DIR/jail.local.backup_$TIMESTAMP" "$FAIL2BAN_JAIL_LOCAL"
            else
                rm -f "$FAIL2BAN_JAIL_LOCAL"
            fi
            
            echo -e "${YELLOW}Starting Fail2ban with previous configuration...${NC}"
            systemctl start fail2ban 2>/dev/null || true
        fi
    fi
}

# Manage Fail2ban
manage_fail2ban "$SSH_PORT"

echo -e "${GREEN}[5/8] Modifying SSH configuration parameters...${NC}"

# Function to update SSH config
update_ssh_config() {
    local parameter="$1"
    local value="$2"
    local config_file="$3"
    
    if grep -qE "^[#]*[[:space:]]*${parameter}[[:space:]]" "$config_file"; then
        current_value=$(grep -E "^[#]*[[:space:]]*${parameter}[[:space:]]" "$config_file" | head -1 | awk '{print $2}')
        if [[ "$current_value" == "$value" ]] && ! grep -qE "^#[#]*[[:space:]]*${parameter}[[:space:]]" "$config_file"; then
            echo -e "${YELLOW}  $parameter is already $value${NC}"
        else
            sed -i "s|^[#]*[[:space:]]*${parameter}[[:space:]].*|${parameter} ${value}|" "$config_file"
            echo -e "${GREEN}  Updated $parameter to $value${NC}"
        fi
    else
        echo "${parameter} ${value}" >> "$config_file"
        echo -e "${GREEN}  Added $parameter = $value${NC}"
    fi
}

echo -e "${BLUE}Updating SSH configuration:${NC}"
update_ssh_config "Port" "$SSH_PORT" "$SSHD_CONFIG"
update_ssh_config "PermitRootLogin" "without-password" "$SSHD_CONFIG"
update_ssh_config "PasswordAuthentication" "no" "$SSHD_CONFIG"
update_ssh_config "PubkeyAuthentication" "yes" "$SSHD_CONFIG"
update_ssh_config "ChallengeResponseAuthentication" "no" "$SSHD_CONFIG"
update_ssh_config "PermitEmptyPasswords" "no" "$SSHD_CONFIG"
update_ssh_config "AuthorizedKeysFile" ".ssh/authorized_keys" "$SSHD_CONFIG"
update_ssh_config "MaxAuthTries" "3" "$SSHD_CONFIG"
update_ssh_config "MaxSessions" "10" "$SSHD_CONFIG"
update_ssh_config "LoginGraceTime" "30" "$SSHD_CONFIG"
update_ssh_config "StrictModes" "yes" "$SSHD_CONFIG"
update_ssh_config "UseDNS" "no" "$SSHD_CONFIG"
update_ssh_config "ClientAliveInterval" "300" "$SSHD_CONFIG"
update_ssh_config "ClientAliveCountMax" "3" "$SSHD_CONFIG"
update_ssh_config "X11Forwarding" "no" "$SSHD_CONFIG"

echo ""
echo -e "${GREEN}[6/8] Testing SSH configuration...${NC}"
if sshd -t; then
    echo -e "${GREEN}SSH configuration syntax is valid.${NC}"
else
    echo -e "${RED}SSH configuration test failed! Restoring backup...${NC}"
    cp "$BACKUP_DIR/sshd_config.backup_$TIMESTAMP" "$SSHD_CONFIG"
    exit 1
fi

echo -e "${GREEN}[7/8] Restarting services...${NC}"
systemctl restart sshd
echo -e "${GREEN}SSH service restarted.${NC}"

echo -e "${GREEN}[8/8] Verifying configuration...${NC}"
echo ""
echo -e "${CYAN}═══════════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}  CONFIGURATION VERIFICATION${NC}"
echo -e "${CYAN}═══════════════════════════════════════════════════════════${NC}"
echo ""

echo -e "${YELLOW}SSH Configuration:${NC}"
sshd -T 2>/dev/null | grep -E '^port |^permitrootlogin |^pubkeyauthentication |^passwordauthentication' || true

echo ""
echo -e "${YELLOW}SSH Listening:${NC}"
ss -tlnp 2>/dev/null | grep sshd || netstat -tlnp 2>/dev/null | grep sshd || echo "Check with: ss -tlnp | grep sshd"

echo ""
echo -e "${YELLOW}Fail2ban Status:${NC}"
if command -v fail2ban-client >/dev/null 2>&1; then
    if systemctl is-active --quiet fail2ban; then
        echo -e "${GREEN}Fail2ban is running${NC}"
        fail2ban-client status 2>/dev/null
    else
        echo -e "${RED}Fail2ban is NOT running${NC}"
        echo -e "${YELLOW}Check: systemctl status fail2ban${NC}"
        echo -e "${YELLOW}Check: journalctl -u fail2ban -n 30${NC}"
        echo -e "${YELLOW}Test: fail2ban-server -t${NC}"
    fi
else
    echo "Fail2ban not installed"
fi

echo ""
SERVER_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[[ -z "$SERVER_IP" ]] && SERVER_IP="your-server-ip"

echo -e "${GREEN}=== Setup Complete ===${NC}"
echo ""
echo -e "Connect: ${GREEN}ssh -p $SSH_PORT root@$SERVER_IP${NC}"
echo ""
echo -e "${RED}TEST YOUR CONNECTION BEFORE CLOSING THIS SESSION!${NC}"
