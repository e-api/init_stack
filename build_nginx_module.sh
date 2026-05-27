#!/bin/bash
# Build ModSecurity Nginx Module (Debian 13 compatible)
# Works whether Nginx is running or not
set -e

echo "=== Building ModSecurity Nginx Module ==="

# Install build dependencies (libpcre2-dev for Debian 13)
sudo apt install -y libpcre2-dev libssl-dev zlib1g-dev

# Create build directory
BUILD_DIR="/tmp/modsec_nginx_build"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# Get Nginx version
NGINX_VERSION=$(nginx -v 2>&1 | grep -oP '\d+\.\d+\.\d+')
echo "Nginx version: $NGINX_VERSION"

# Clone connector
echo "Cloning ModSecurity-nginx connector..."
git clone --depth 1 https://github.com/owasp-modsecurity/ModSecurity-nginx.git

# Download matching Nginx source
echo "Downloading Nginx source..."
wget "http://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz"
tar -xzf "nginx-${NGINX_VERSION}.tar.gz"

# Build module
echo "Building module..."
cd "nginx-${NGINX_VERSION}"
./configure --with-compat --add-dynamic-module="$BUILD_DIR/ModSecurity-nginx"
make modules

# Install
echo "Installing module..."
sudo mkdir -p /usr/share/nginx/modules
sudo cp objs/ngx_http_modsecurity_module.so /usr/share/nginx/modules/

# Load module
echo "load_module /usr/share/nginx/modules/ngx_http_modsecurity_module.so;" | \
  sudo tee /etc/nginx/modules-enabled/modsecurity.conf

# Test and start/reload Nginx
echo "Testing Nginx configuration..."
if [ -f /run/nginx.pid ] && [ ! -s /run/nginx.pid ]; then
    sudo rm -f /run/nginx.pid
fi

if sudo nginx -t; then
    echo "Configuration test passed!"
    
    if systemctl is-active --quiet nginx; then
        sudo systemctl reload nginx
        echo "✓ Nginx reloaded"
    else
        sudo systemctl start nginx
        echo "✓ Nginx started"
    fi
    
    sudo systemctl enable nginx
    
    echo ""
    echo "✓ SUCCESS! ModSecurity module built and loaded."
    echo "Verify: nginx -V 2>&1 | grep modsecurity"
else
    echo "✗ FAILED"
    exit 1
fi
