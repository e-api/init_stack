#!/bin/bash

set -e  # Exit immediately on error

# Color output
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${GREEN}=== PHP 8.5 Installation Script (Debian 13) ===${NC}"

# 1. Add PHP 8.5 repository
echo -e "${GREEN}[1/3] Adding PHP repository...${NC}"
sudo apt update
sudo apt install -y lsb-release ca-certificates curl
sudo curl -sSLo /usr/share/keyrings/deb.sury.org-php.gpg https://packages.sury.org/php/apt.gpg
echo "deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ $(lsb_release -sc) main" | sudo tee /etc/apt/sources.list.d/php.list > /dev/null
sudo apt update

# 2. Install PHP 8.5 with extensions (including pdo_pgsql)
echo -e "${GREEN}[2/3] Installing PHP 8.5 and extensions...${NC}"
sudo apt install -y \
    php8.5 \
    php8.5-cli \
    php8.5-fpm \
    php8.5-common \
    php8.5-pgsql \
    php8.5-curl \
    php8.5-gd \
    php8.5-mbstring \
    php8.5-xml \
    php8.5-zip \
    php8.5-intl \
    php8.5-bcmath \
    php8.5-soap \
    php8.5-imagick

# 3. Verify installation
echo -e "${GREEN}[3/3] Verifying installation...${NC}"
echo -e "\nPHP version:"
php -v | head -1

echo -e "\nPostgreSQL extensions:"
if php -m | grep -q pdo_pgsql; then
    echo -e "${GREEN}✓ pdo_pgsql loaded${NC}"
else
    echo -e "${RED}✗ pdo_pgsql not found${NC}"
fi

if php -m | grep -q pgsql; then
    echo -e "${GREEN}✓ pgsql loaded${NC}"
else
    echo -e "${RED}✗ pgsql not found${NC}"
fi

echo -e "\nAll installed extensions:"
php -m

# Restart FPM if installed
if systemctl list-unit-files | grep -q php8.5-fpm; then
    sudo systemctl restart php8.5-fpm
    echo -e "\n${GREEN}✓ PHP 8.5-FPM restarted${NC}"
fi

echo -e "\n${GREEN}=== Installation Complete ===${NC}"
