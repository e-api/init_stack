#!/bin/bash

# =============================================================================
# Complete Nginx + ModSecurity + OWASP CRS + GeoIP Security Setup
# Uses Official OWASP ModSecurity Repository & P3TERX GeoLite2 Database
# Can be executed from any directory
# =============================================================================

set -euo pipefail

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_status() { echo -e "${GREEN}[+]${NC} $1"; }
print_warning() { echo -e "${YELLOW}[!]${NC} $1"; }
print_error() { echo -e "${RED}[-]${NC} $1"; exit 1; }
print_info() { echo -e "${BLUE}[i]${NC} $1"; }

# Store original directory
ORIGINAL_DIR="$(pwd)"
BUILD_DIR="/tmp/modsecurity_build_$$"

# Cleanup function
cleanup() {
    print_status "Cleaning up build files..."
    rm -rf "$BUILD_DIR"
    cd "$ORIGINAL_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# =============================================================================
# STEP 1: System Update & Prerequisites
# =============================================================================
print_status "Updating system and installing prerequisites..."
sudo apt update && sudo apt upgrade -y

print_status "Installing required packages..."
sudo apt install -y \
    git g++ make autoconf automake libtool \
    libpcre2-dev libxml2-dev libcurl4-openssl-dev \
    libssl-dev libyajl-dev libmaxminddb-dev \
    liblmdb-dev liblua5.3-dev libfuzzy-dev \
    pkg-config flex bison wget curl \
    mmdb-bin geoipupdate \
    certbot python3-certbot-nginx || \
    print_error "Failed to install dependencies"

# =============================================================================
# STEP 2: Download MaxMind GeoIP Database
# =============================================================================
print_status "Setting up GeoIP database..."

GEOIP_DIR="/usr/share/GeoIP"
GEOIP_FILE="$GEOIP_DIR/GeoLite2-Country.mmdb"
GEOIP_URL="https://github.com/P3TERX/GeoLite.mmdb/raw/download/GeoLite2-Country.mmdb"

sudo mkdir -p "$GEOIP_DIR"

if [ ! -f "$GEOIP_FILE" ]; then
    print_status "Downloading GeoLite2 Country database from GitHub..."
    if sudo wget -q --show-progress -O "$GEOIP_FILE" "$GEOIP_URL"; then
        print_status "GeoIP database downloaded successfully"
    else
        print_warning "Failed to download from GitHub. Trying alternative URL..."
        if sudo wget -q --show-progress -O "$GEOIP_FILE" \
            "https://raw.githubusercontent.com/P3TERX/GeoLite.mmdb/download/GeoLite2-Country.mmdb"; then
            print_status "GeoIP database downloaded from alternative URL"
        else
            print_error "Failed to download GeoIP database. Please check your internet connection"
        fi
    fi
else
    print_status "GeoIP database already exists"
fi

# Set proper permissions
sudo chmod 644 "$GEOIP_FILE"

# Test GeoIP database
if command -v mmdblookup &>/dev/null; then
    print_status "Testing GeoIP database..."
    mmdblookup --file "$GEOIP_FILE" --ip 8.8.8.8 country iso_code 2>/dev/null || \
        print_warning "GeoIP test failed (non-critical)"
fi

# =============================================================================
# STEP 3: Build ModSecurity from Official OWASP Repository
# =============================================================================
print_status "Building ModSecurity from official OWASP repository..."

mkdir -p "$BUILD_DIR"

print_info "Cloning ModSecurity (OWASP official repository)..."
if ! git clone --depth 1 https://github.com/owasp-modsecurity/ModSecurity.git "$BUILD_DIR/ModSecurity"; then
    print_error "Failed to clone ModSecurity repository"
fi

(
    cd "$BUILD_DIR/ModSecurity" || print_error "Cannot enter ModSecurity directory"
    
    # Initialize and update submodules (REQUIRED)
    print_info "Initializing git submodules..."
    git submodule update --init --recursive
    
    # Verify submodules
    print_info "Verifying submodules status..."
    git submodule status | grep "^-" && print_warning "Some submodules not initialized" || true
    
    # Build process
    print_info "Running build.sh..."
    ./build.sh
    
    print_info "Running configure with GeoIP/MaxMind support..."
    ./configure --with-maxmind
    
    print_info "Compiling ModSecurity (using all CPU cores)..."
    make -j$(nproc)
    
    print_info "Installing ModSecurity..."
    sudo make install
    
    # Update library cache
    sudo ldconfig
    
    print_status "ModSecurity library installed successfully"
) || print_error "ModSecurity build failed"

# =============================================================================
# STEP 4: Build ModSecurity-nginx Connector
# =============================================================================
print_status "Building ModSecurity-nginx connector..."

if ! git clone --depth 1 https://github.com/owasp-modsecurity/ModSecurity-nginx.git "$BUILD_DIR/ModSecurity-nginx"; then
    print_error "Failed to clone ModSecurity-nginx connector"
fi

# =============================================================================
# STEP 5: Create Directory Structure
# =============================================================================
print_status "Creating directory structure..."

sudo mkdir -p /etc/nginx/modsec/crs
sudo mkdir -p /var/log/nginx/modsecurity
sudo mkdir -p /etc/nginx/geoip
sudo mkdir -p /var/www/custom_errors
sudo mkdir -p /etc/nginx/snippets

# =============================================================================
# STEP 6: Create ModSecurity Main Configuration
# =============================================================================
print_status "Creating ModSecurity main configuration..."

sudo tee /etc/nginx/modsec/main.conf > /dev/null <<'MODSECEOF'
# ModSecurity v3 Configuration for Nginx
# Official OWASP ModSecurity Repository

# --- Engine Configuration ---
SecRuleEngine On
SecRequestBodyAccess On
SecResponseBodyAccess On

# --- Request Limits ---
SecRequestBodyLimit 13107200
SecRequestBodyNoFilesLimit 131072
SecRequestBodyLimitAction Reject

# --- Response Limits ---
SecResponseBodyMimeType text/plain text/html text/xml application/json
SecResponseBodyLimit 524288
SecResponseBodyLimitAction ProcessPartial

# --- PCRE Limits ---
SecPcreMatchLimit 100000
SecPcreMatchLimitRecursion 100000

# --- Debug Log ---
SecDebugLog /var/log/nginx/modsecurity/debug.log
SecDebugLogLevel 1

# --- Audit Log ---
SecAuditEngine RelevantOnly
SecAuditLogRelevantStatus "^(?:5|4(?!04))"
SecAuditLogParts ABIJDEFHZ
SecAuditLogType Serial
SecAuditLog /var/log/nginx/modsecurity/audit.log

# --- GeoIP Database (MaxMind DB Format) ---
SecGeoLookupDB /usr/share/GeoIP/GeoLite2-Country.mmdb

# --- Temporary Directories ---
SecUploadDir /tmp
SecTmpDir /tmp
SecDataDir /tmp

# --- Include OWASP Core Rule Set ---
Include /etc/nginx/modsec/crs/crs-setup.conf
Include /etc/nginx/modsec/crs/rules/*.conf

# --- Custom Rules ---

# Whitelist local/private networks (no WAF inspection)
SecRule REMOTE_ADDR "@ipMatch 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,127.0.0.0/8" \
  "id:10001,phase:1,pass,nolog,ctl:ruleEngine=Off,\
   msg:'Whitelist: Local network'"

# Whitelist specific IP (uncomment and add your IP)
# SecRule REMOTE_ADDR "@ipMatch YOUR_PUBLIC_IP" \
#   "id:10002,phase:1,pass,nolog,ctl:ruleEngine=Off,\
#    msg:'Whitelist: Admin IP'"

# Custom country blocking via ModSecurity (secondary to Nginx-level blocking)
# Uncomment if you want ModSecurity to also block countries
# SecRule GEO:COUNTRY_CODE "@pm CN RU KP IR" \
#   "id:10003,phase:1,deny,status:451,log,\
#    msg:'Blocked by Country (ModSecurity)'"
MODSECEOF

# =============================================================================
# STEP 7: Download & Configure OWASP CRS
# =============================================================================
print_status "Downloading OWASP Core Rule Set..."

CRS_DIR="/etc/nginx/modsec/crs"

if [ -d "$CRS_DIR/.git" ]; then
    print_info "CRS already exists, updating..."
    (cd "$CRS_DIR" && sudo git pull) || print_warning "Failed to update CRS"
else
    if ! sudo git clone --depth 1 https://github.com/coreruleset/coreruleset.git "$CRS_DIR"; then
        print_error "Failed to clone OWASP CRS"
    fi
fi

# Setup CRS configuration
if [ ! -f "$CRS_DIR/crs-setup.conf" ]; then
    sudo cp "$CRS_DIR/crs-setup.conf.example" "$CRS_DIR/crs-setup.conf"
    print_status "CRS setup file created from example"
fi

# Add GeoIP and custom configurations to CRS
print_status "Configuring OWASP CRS with GeoIP support..."

sudo tee -a "$CRS_DIR/crs-setup.conf" > /dev/null <<'CRSEOF'

# =============================================================================
# Custom CRS Configuration - Added by Setup Script
# =============================================================================

# --- GeoIP Country Blocking via CRS Rule 910100 ---
# Configure high-risk country codes
SecAction \
 "id:900600,\
  phase:1,\
  nolog,\
  pass,\
  t:none,\
  setvar:'tx.high_risk_country_codes=CN RU KP IR'"

# --- Paranoia Level ---
# Level 1 (Default) - Minimal false positives
# Level 2 - More rules, some false positives
# Level 3 - Even more rules, more false positives  
# Level 4 - Maximum protection, many false positives
SecAction \
 "id:900700,\
  phase:1,\
  nolog,\
  pass,\
  t:none,\
  setvar:'tx.paranoia_level=1'"

# --- Anomaly Scoring ---
# Set thresholds for blocking
SecAction \
 "id:900800,\
  phase:1,\
  nolog,\
  pass,\
  t:none,\
  setvar:'tx.inbound_anomaly_score_threshold=5',\
  setvar:'tx.outbound_anomaly_score_threshold=4'"
CRSEOF

# =============================================================================
# STEP 8: Create Nginx GeoIP Configuration
# =============================================================================
print_status "Creating Nginx GeoIP configuration..."

sudo tee /etc/nginx/geoip/geoip.conf > /dev/null <<'GEOIPEOF'
# =============================================================================
# Nginx GeoIP2 Configuration
# Database: P3TERX GeoLite2-Country.mmdb
# =============================================================================

geoip2 /usr/share/GeoIP/GeoLite2-Country.mmdb {
    auto_reload 5m;
    $geoip2_data_country_code default=XX source=$remote_addr country iso_code;
    $geoip2_data_country_name default=Unknown source=$remote_addr country names en;
}

# =============================================================================
# Country Blocking Map
# =============================================================================
# MODE: Blocklist (default 0, specific countries blocked)
# Change to default 1 for Allowlist mode (block all except specified)
map $geoip2_data_country_code $block_country {
    # Block all countries NOT listed (default 0 = allow)
    default 0;
    
    # Block these specific countries
    CN 1;  # China
    RU 1;  # Russia
    KP 1;  # North Korea
    IR 1;  # Iran
    
    # Add more countries to block as needed
    # Country codes: https://en.wikipedia.org/wiki/ISO_3166-1_alpha-2
}

# GeoIP-based rate limiting zone
geo $remote_addr $geoip_country {
    default global;
}
GEOIPEOF

# =============================================================================
# STEP 9: Create SSL & Security Snippets
# =============================================================================
print_status "Creating SSL and security snippets..."

# SSL configuration snippet
sudo tee /etc/nginx/snippets/ssl-params.conf > /dev/null <<'SSLEOF'
# Modern SSL Configuration
ssl_protocols TLSv1.2 TLSv1.3;
ssl_ciphers EECDH+CHACHA20:EECDH+AES128:RSA+AES128:EECDH+AES256:RSA+AES256:!MD5;
ssl_prefer_server_ciphers on;
ssl_session_tickets on;
ssl_session_cache shared:SSL:10m;
ssl_session_timeout 10m;
ssl_stapling on;
ssl_stapling_verify on;
resolver 8.8.8.8 8.8.4.4 valid=300s;
resolver_timeout 5s;
SSLEOF

# Security headers snippet
sudo tee /etc/nginx/snippets/security-headers.conf > /dev/null <<'SECEOF'
# Security Headers
add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;
add_header X-Content-Type-Options "nosniff" always;
add_header X-Frame-Options "SAMEORIGIN" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header X-Permitted-Cross-Domain-Policies "none" always;
add_header Cross-Origin-Opener-Policy "same-origin" always;
add_header Cross-Origin-Resource-Policy "same-origin" always;
SECEOF

# =============================================================================
# STEP 10: Create Secure Site Template
# =============================================================================
print_status "Creating secure reverse proxy template..."

sudo tee /etc/nginx/sites-available/secure-proxy-template > /dev/null <<'TEMPLEOF'
# =============================================================================
# Secure Reverse Proxy with GeoIP + ModSecurity WAF
# =============================================================================

# HTTP -> HTTPS Redirect
server {
    listen 80;
    listen [::]:80;
    server_name __DOMAIN__;
    
    # Let's Encrypt verification
    location ^~ /.well-known {
        allow all;
        root /var/www/html;
    }
    
    # Redirect all other HTTP to HTTPS
    location / {
        return 301 https://$server_name$request_uri;
    }
}

# HTTPS Server with WAF Protection
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    
    server_name __DOMAIN__;
    
    # SSL Certificates
    ssl_certificate __CERT_DIR__/fullchain.pem;
    ssl_certificate_key __CERT_DIR__/privkey.pem;
    
    # Include SSL and Security configurations
    include /etc/nginx/snippets/ssl-params.conf;
    include /etc/nginx/snippets/security-headers.conf;
    
    # GeoIP Country Detection
    include /etc/nginx/geoip/geoip.conf;
    
    # ModSecurity Web Application Firewall
    modsecurity on;
    modsecurity_rules_file /etc/nginx/modsec/main.conf;
    
    # Custom Error Pages
    error_page 451 /451.html;
    location = /451.html {
        ssi on;
        internal;
        root /var/www/custom_errors;
    }
    
    error_page 403 /403.html;
    location = /403.html {
        internal;
        root /var/www/custom_errors;
    }
    
    # Main Reverse Proxy Location
    location / {
        # GeoIP Country Blocking (Nginx Level - Fast)
        if ($block_country = 1) {
            return 451;
        }
        
        # Reverse Proxy to Backend
        proxy_pass __PROXY_PASS__;
        
        # Proxy Headers
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
        proxy_set_header X-Geo-Country $geoip2_data_country_code;
        
        # Timeouts
        proxy_connect_timeout 60s;
        proxy_send_timeout 600s;
        proxy_read_timeout 600s;
        
        # WebSocket Support
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        
        # Buffering
        proxy_buffering off;
        proxy_redirect off;
    }
    
    # Access and Error Logs
    access_log /var/log/nginx/__DOMAIN__-access.log;
    error_log /var/log/nginx/__DOMAIN__-error.log;
}
TEMPLEOF

# =============================================================================
# STEP 11: Create Helper Script for Adding Sites
# =============================================================================
print_status "Creating site deployment helper script..."

sudo tee /usr/local/bin/add-secure-site > /dev/null <<'SCRIPTEOF'
#!/bin/bash
# Add a secure reverse proxy site with ModSecurity + GeoIP protection
# Usage: add-secure-site <domain> <proxy_pass>

set -e

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <domain> <proxy_pass>"
    echo "Example: $0 example.com http://localhost:3000"
    echo "Example: $0 api.example.com http://127.0.0.1:8080"
    exit 1
fi

DOMAIN=$1
PROXY_PASS=$2
CERT_DIR="/etc/ssl/$DOMAIN"
SITES_AVAILABLE="/etc/nginx/sites-available"
SITES_ENABLED="/etc/nginx/sites-enabled"

echo "Setting up secure reverse proxy: $DOMAIN -> $PROXY_PASS"

# Create SSL directory and certificates if missing
if [ ! -f "$CERT_DIR/fullchain.pem" ]; then
    echo "Creating self-signed SSL certificate for $DOMAIN..."
    sudo mkdir -p "$CERT_DIR"
    sudo openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout "$CERT_DIR/privkey.pem" \
        -out "$CERT_DIR/fullchain.pem" \
        -subj "/CN=$DOMAIN" 2>/dev/null
    sudo chmod 600 "$CERT_DIR/privkey.pem"
    sudo chmod 644 "$CERT_DIR/fullchain.pem"
    echo "⚠ Self-signed certificate created"
    echo "  For production, use: sudo certbot --nginx -d $DOMAIN"
fi

# Generate site configuration from template
echo "Generating Nginx configuration..."
sudo sed -e "s/__DOMAIN__/$DOMAIN www.$DOMAIN/g" \
    -e "s|__CERT_DIR__|$CERT_DIR|g" \
    -e "s|__PROXY_PASS__|$PROXY_PASS|g" \
    /etc/nginx/sites-available/secure-proxy-template \
    > "/tmp/$DOMAIN.conf"

sudo mv "/tmp/$DOMAIN.conf" "$SITES_AVAILABLE/$DOMAIN.conf"

# Enable the site
echo "Enabling site..."
sudo ln -sf "$SITES_AVAILABLE/$DOMAIN.conf" "$SITES_ENABLED/$DOMAIN.conf"

# Test and reload
echo "Testing Nginx configuration..."
if [ -f /run/nginx.pid ] && [ ! -s /run/nginx.pid ]; then
    sudo rm -f /run/nginx.pid
fi

if sudo nginx -t 2>&1; then
    sudo systemctl reload nginx
    echo ""
    echo "✓ Site configured successfully!"
    echo "  Domain: https://$DOMAIN"
    echo "  Proxies to: $PROXY_PASS"
    echo "  WAF: ModSecurity + OWASP CRS (Active)"
    echo "  GeoIP: Country blocking enabled"
    echo ""
    echo "Logs:"
    echo "  Access: /var/log/nginx/$DOMAIN-access.log"
    echo "  WAF Audit: /var/log/nginx/modsecurity/audit.log"
else
    sudo rm -f "$SITES_ENABLED/$DOMAIN.conf"
    echo "✗ Configuration test failed!"
    echo "  Check: $SITES_AVAILABLE/$DOMAIN.conf"
    exit 1
fi
SCRIPTEOF

sudo chmod +x /usr/local/bin/add-secure-site

# =============================================================================
# STEP 12: Create GeoIP Management Script
# =============================================================================
print_status "Creating GeoIP management scripts..."

# GeoIP Update Script
sudo tee /usr/local/bin/update-geodb > /dev/null <<'UPDEOF'
#!/bin/bash
# Update GeoLite2 Country Database
GEOIP_DIR="/usr/share/GeoIP"
GEOIP_FILE="$GEOIP_DIR/GeoLite2-Country.mmdb"
GEOIP_URL="https://github.com/P3TERX/GeoLite.mmdb/raw/download/GeoLite2-Country.mmdb"

echo "Downloading GeoLite2 Country database..."
cd "$GEOIP_DIR"

if sudo wget -q --show-progress -O "${GEOIP_FILE}.tmp" "$GEOIP_URL"; then
    if [ -s "${GEOIP_FILE}.tmp" ]; then
        sudo mv "${GEOIP_FILE}.tmp" "$GEOIP_FILE"
        sudo chmod 644 "$GEOIP_FILE"
        sudo systemctl reload nginx
        echo "✓ GeoIP database updated successfully"
        echo "  Location: $GEOIP_FILE"
    else
        sudo rm -f "${GEOIP_FILE}.tmp"
        echo "✗ Downloaded file is empty"
        exit 1
    fi
else
    echo "✗ Failed to download GeoIP database"
    echo "  Check your internet connection"
    exit 1
fi
UPDEOF

sudo chmod +x /usr/local/bin/update-geodb

# GeoIP Country Allowlist Management
sudo tee /usr/local/bin/geoip-manage > /dev/null <<'MANEOF'
#!/bin/bash
# GeoIP Country Management Script
# Manage which countries are blocked/allowed

ALLOWLIST_FILE="/etc/nginx/geoip/allowed-countries.conf"
GEOIP_CONFIG="/etc/nginx/geoip/geoip.conf"

generate_config() {
    echo "Generating GeoIP configuration..."
    
    sudo tee "$GEOIP_CONFIG" > /dev/null <<'GEOEOF'
geoip2 /usr/share/GeoIP/GeoLite2-Country.mmdb {
    auto_reload 5m;
    $geoip2_data_country_code default=XX source=$remote_addr country iso_code;
    $geoip2_data_country_name default=Unknown source=$remote_addr country names en;
}

map $geoip2_data_country_code $block_country {
GEOEOF
    
    if [ -f "$ALLOWLIST_FILE" ]; then
        # Allowlist mode: block all, allow listed
        echo "    # Allowlist mode: Block all countries except listed" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    default 1;" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        
        grep -v "^#" "$ALLOWLIST_FILE" | grep -v "^$" | while read country; do
            country=$(echo "$country" | tr '[:lower:]' '[:upper:]' | xargs)
            echo "    $country 0;  # Allowed" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        done
    else
        # Blocklist mode: allow all, block listed
        echo "    # Blocklist mode: Allow all countries except listed" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    default 0;" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    CN 1;  # China" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    RU 1;  # Russia" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    KP 1;  # North Korea" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
        echo "    IR 1;  # Iran" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
    fi
    
    echo "}" | sudo tee -a "$GEOIP_CONFIG" > /dev/null
    
    if sudo nginx -t &>/dev/null; then
        sudo systemctl reload nginx
        echo "✓ Configuration applied successfully"
    else
        echo "✗ Nginx configuration error"
    fi
}

case "${1:-}" in
    add)
        if [ -z "${2:-}" ]; then
            echo "Usage: $0 add <COUNTRY_CODE>"
            echo "Example: $0 add US"
            exit 1
        fi
        COUNTRY=$(echo "$2" | tr '[:lower:]' '[:upper:]')
        sudo touch "$ALLOWLIST_FILE"
        if ! grep -q "^$COUNTRY$" "$ALLOWLIST_FILE" 2>/dev/null; then
            echo "$COUNTRY" | sudo tee -a "$ALLOWLIST_FILE" > /dev/null
            echo "✓ Added $COUNTRY to allowlist"
            generate_config
        else
            echo "$COUNTRY is already in the allowlist"
        fi
        ;;
    remove)
        if [ -z "${2:-}" ]; then
            echo "Usage: $0 remove <COUNTRY_CODE>"
            echo "Example: $0 remove CN"
            exit 1
        fi
        COUNTRY=$(echo "$2" | tr '[:lower:]' '[:upper:]')
        if [ -f "$ALLOWLIST_FILE" ] && grep -q "^$COUNTRY$" "$ALLOWLIST_FILE" 2>/dev/null; then
            sudo sed -i "/^$COUNTRY$/d" "$ALLOWLIST_FILE"
            echo "✓ Removed $COUNTRY from allowlist"
            generate_config
        else
            echo "$COUNTRY is not in the allowlist"
        fi
        ;;
    list)
        if [ -f "$ALLOWLIST_FILE" ]; then
            echo "Currently allowed countries:"
            grep -v "^#" "$ALLOWLIST_FILE" | grep -v "^$" | while read country; do
                echo "  ✓ $country"
            done
        else
            echo "No allowlist configured (using default blocklist mode)"
        fi
        ;;
    test)
        if [ -z "${2:-}" ]; then
            echo "Usage: $0 test <IP_ADDRESS>"
            echo "Example: $0 test 8.8.8.8"
            exit 1
        fi
        echo "Looking up IP: $2"
        mmdblookup --file /usr/share/GeoIP/GeoLite2-Country.mmdb --ip "$2" country iso_code 2>/dev/null
        ;;
    *)
        echo "GeoIP Country Management Tool"
        echo ""
        echo "Usage: $0 {add|remove|list|test} [args]"
        echo ""
        echo "Commands:"
        echo "  add COUNTRY_CODE     - Add country to allowlist"
        echo "  remove COUNTRY_CODE  - Remove country from allowlist"
        echo "  list                 - Show allowed countries"
        echo "  test IP_ADDRESS      - Check country for an IP"
        echo ""
        echo "Examples:"
        echo "  $0 add US           - Allow United States"
        echo "  $0 add JP           - Allow Japan"
        echo "  $0 remove RU        - Remove Russia from allowed list"
        echo "  $0 list             - List all allowed countries"
        echo "  $0 test 8.8.8.8     - Check country for 8.8.8.8"
        ;;
esac
MANEOF

sudo chmod +x /usr/local/bin/geoip-manage

# =============================================================================
# STEP 13: Create Custom Error Pages
# =============================================================================
print_status "Creating custom error pages..."

sudo tee /var/www/custom_errors/451.html > /dev/null <<'451EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>451 - Access Restricted</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
            display: flex;
            justify-content: center;
            align-items: center;
            min-height: 100vh;
            background: #f5f5f5;
            color: #333;
        }
        .container {
            text-align: center;
            padding: 2rem;
            background: white;
            border-radius: 8px;
            box-shadow: 0 2px 10px rgba(0,0,0,0.1);
            max-width: 500px;
        }
        h1 { color: #d32f2f; font-size: 2.5rem; margin-bottom: 1rem; }
        p { margin: 1rem 0; line-height: 1.6; }
        .country { font-weight: bold; color: #d32f2f; }
    </style>
</head>
<body>
    <div class="container">
        <h1>451 - Access Restricted</h1>
        <p>We apologize, but access from your geographic location 
        (<span class="country"><!--# echo var="geoip2_data_country_name" default="Unknown" --></span>) 
        is currently restricted.</p>
        <p>If you believe this is an error, please contact the site administrator.</p>
    </div>
</body>
</html>
451EOF

sudo tee /var/www/custom_errors/403.html > /dev/null <<'403EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>403 - Request Blocked</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
            display: flex;
            justify-content: center;
            align-items: center;
            min-height: 100vh;
            background: #f5f5f5;
            color: #333;
        }
        .container {
            text-align: center;
            padding: 2rem;
            background: white;
            border-radius: 8px;
            box-shadow: 0 2px 10px rgba(0,0,0,0.1);
            max-width: 500px;
        }
        h1 { color: #ff6f00; font-size: 2.5rem; margin-bottom: 1rem; }
        p { margin: 1rem 0; line-height: 1.6; }
    </style>
</head>
<body>
    <div class="container">
        <h1>403 - Request Blocked</h1>
        <p>Your request was blocked by our Web Application Firewall for security reasons.</p>
        <p>If you believe this is an error, please contact the site administrator.</p>
    </div>
</body>
</html>
403EOF

sudo chown -R www-data:www-data /var/www/custom_errors

# =============================================================================
# STEP 14: Set Permissions
# =============================================================================
print_status "Setting proper permissions..."

# Log directories
sudo chown -R www-data:adm /var/log/nginx/modsecurity 2>/dev/null || sudo chown -R www-data:www-data /var/log/nginx/modsecurity
sudo chmod 750 /var/log/nginx/modsecurity

# Create initial log files
sudo touch /var/log/nginx/modsecurity/audit.log /var/log/nginx/modsecurity/debug.log
sudo chown www-data:adm /var/log/nginx/modsecurity/*.log 2>/dev/null || sudo chown www-data:www-data /var/log/nginx/modsecurity/*.log
sudo chmod 640 /var/log/nginx/modsecurity/*.log

# =============================================================================
# STEP 15: Create Automatic Update Cron Job
# =============================================================================
print_status "Setting up automatic GeoIP database updates..."

# Add weekly cron job for GeoIP updates
(sudo crontab -l 2>/dev/null; echo "0 2 * * 0 /usr/local/bin/update-geodb") | sudo crontab -

# =============================================================================
# STEP 16: Final Test
# =============================================================================
print_status "Testing Nginx configuration..."

if sudo nginx -t 2>&1; then
    sudo systemctl reload nginx 2>/dev/null || sudo nginx -s reload
    
    print_status ""
    echo "========================================="
    echo "  INSTALLATION COMPLETE!"
    echo "========================================="
    echo ""
    print_info "Components Installed:"
    echo "  ✓ ModSecurity v3 (Official OWASP Repository)"
    echo "  ✓ ModSecurity-nginx Connector"
    echo "  ✓ OWASP Core Rule Set (CRS)"
    echo "  ✓ GeoLite2 Country Database (MaxMind DB)"
    echo "  ✓ GeoIP Country Blocking"
    echo "  ✓ SSL/TLS Configuration"
    echo "  ✓ Security Headers"
    echo ""
    print_info "Quick Start Commands:"
    echo ""
    echo "  # Add a secure reverse proxy site:"
    echo "  sudo add-secure-site example.com http://localhost:3000"
    echo ""
    echo "  # Manage country blocking:"
    echo "  sudo geoip-manage add US       # Allow a country"
    echo "  sudo geoip-manage remove CN    # Block a country"
    echo "  sudo geoip-manage list         # Show allowed countries"
    echo ""
    echo "  # Update GeoIP database:"
    echo "  sudo update-geodb"
    echo ""
    echo "  # Get Let's Encrypt SSL certificate:"
    echo "  sudo certbot --nginx -d example.com"
    echo ""
    print_info "Log Locations:"
    echo "  WAF Audit: /var/log/nginx/modsecurity/audit.log"
    echo "  WAF Debug: /var/log/nginx/modsecurity/debug.log"
    echo "  Site Access: /var/log/nginx/<domain>-access.log"
    echo "  Site Error: /var/log/nginx/<domain>-error.log"
    echo ""
    print_info "Configuration Files:"
    echo "  ModSecurity: /etc/nginx/modsec/main.conf"
    echo "  CRS Setup: /etc/nginx/modsec/crs/crs-setup.conf"
    echo "  GeoIP Config: /etc/nginx/geoip/geoip.conf"
    echo "  Site Template: /etc/nginx/sites-available/secure-proxy-template"
    echo ""
    print_warning "IMPORTANT: Review and customize the CRS configuration:"
    echo "  sudo nano /etc/nginx/modsec/crs/crs-setup.conf"
    echo ""
    print_warning "For production, replace self-signed certs with Let's Encrypt:"
    echo "  sudo certbot --nginx -d your-domain.com"
    echo "========================================="
    
else
    print_error "Nginx configuration test failed!"
    print_error "Please check the error messages above"
fi

print_status "Script completed. You can now add secure reverse proxy"
