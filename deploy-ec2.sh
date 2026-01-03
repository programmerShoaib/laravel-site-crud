#!/bin/bash

# ============================================
# Laravel Site CRUD - EC2 Deployment Script
# ============================================

echo "=========================================="
echo "  Laravel Site CRUD - EC2 Deployment"
echo "=========================================="

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

print_success() { echo -e "${GREEN}[✓]${NC} $1"; }
print_error() { echo -e "${RED}[✗]${NC} $1"; }
print_info() { echo -e "${YELLOW}[!]${NC} $1"; }

# Check if running as root
if [ "$EUID" -ne 0 ]; then 
    print_error "Please run as root or use sudo"
    exit 1
fi

# Get Public IP
get_ip() {
    IP=$(curl -s http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || echo "localhost")
    echo $IP
}

PUBLIC_IP=$(get_ip)

# ============================================
# STEP 1: System Update & Package Installation
# ============================================

print_info "Step 1: Updating system and installing packages..."

# Update system
dnf update -y

# Install Apache (httpd)
dnf install -y httpd httpd-tools

# Install PHP 8.2
dnf install -y php php-cli php-fpm php-mysqlnd php-pdo \
php-xml php-gd php-mbstring php-curl php-bcmath php-json \
php-zip php-opcache

# Install MariaDB
dnf install -y mariadb105-server mariadb105

# Install Git and tools
dnf install -y git wget curl unzip

# Install Composer
php -r "copy('https://getcomposer.org/installer', 'composer-setup.php');"
php composer-setup.php --install-dir=/usr/local/bin --filename=composer
php -r "unlink('composer-setup.php');"

print_success "Packages installed successfully"

# ============================================
# STEP 2: Start and Configure Services
# ============================================

print_info "Step 2: Starting and configuring services..."

# Start Apache
systemctl start httpd
systemctl enable httpd

# Start MariaDB
systemctl start mariadb
systemctl enable mariadb

# Secure MariaDB
SECURE_MYSQL=$(expect -c "
set timeout 10
spawn mysql_secure_installation
expect \"Enter current password for root (enter for none):\"
send \"\r\"
expect \"Set root password?\"
send \"Y\r\"
expect \"New password:\"
send \"Laravel@123\r\"
expect \"Re-enter new password:\"
send \"Laravel@123\r\"
expect \"Remove anonymous users?\"
send \"Y\r\"
expect \"Disallow root login remotely?\"
send \"Y\r\"
expect \"Remove test database and access to it?\"
send \"Y\r\"
expect \"Reload privilege tables now?\"
send \"Y\r\"
expect eof
")

echo "$SECURE_MYSQL"

print_success "Services configured successfully"

# ============================================
# STEP 3: Configure Firewall
# ============================================

print_info "Step 3: Configuring firewall..."

# Install and configure firewalld
dnf install -y firewalld
systemctl start firewalld
systemctl enable firewalld

# Open ports
firewall-cmd --permanent --add-service=http
firewall-cmd --permanent --add-service=https
firewall-cmd --reload

print_success "Firewall configured"

# ============================================
# STEP 4: Deploy Laravel Application
# ============================================

print_info "Step 4: Deploying Laravel application..."

# Create web directory
WEB_DIR="/var/www/laravel-site-crud"
mkdir -p $WEB_DIR

# Extract or clone the application
# Assuming the code is already in /tmp/laravel-site-crud
if [ -d "/tmp/laravel-site-crud" ]; then
    cp -r /tmp/laravel-site-crud/* $WEB_DIR/
    cp -r /tmp/laravel-site-crud/.env.example $WEB_DIR/
else
    print_info "Creating fresh Laravel application structure..."
    # Create basic Laravel structure
    cd $WEB_DIR
    
    # Create required directories
    mkdir -p app/Http/Controllers
    mkdir -p app/Models
    mkdir -p database/migrations
    mkdir -p database/seeders
    mkdir -p resources/views/{layouts,products}
    mkdir -p storage/{app,framework,logs}
    mkdir -p bootstrap/cache
    mkdir -p public
    
    # Set permissions
    chmod -R 775 storage bootstrap/cache
    chown -R apache:apache $WEB_DIR
fi

# Navigate to application directory
cd $WEB_DIR

# ============================================
# STEP 5: Configure Laravel Environment
# ============================================

print_info "Step 5: Configuring Laravel environment..."

# Create .env file if not exists
if [ ! -f ".env" ]; then
    cp .env.example .env
    
    # Generate app key
    php artisan key:generate
    
    # Update .env with EC2 configuration
    cat > .env << EOF
APP_NAME="Laravel Site CRUD"
APP_ENV=production
APP_DEBUG=false
APP_URL=http://${PUBLIC_IP}

DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=laravel_crud
DB_USERNAME=root
DB_PASSWORD=Laravel@123

CACHE_DRIVER=file
SESSION_DRIVER=file
SESSION_LIFETIME=120
QUEUE_CONNECTION=sync

FILESYSTEM_DISK=public

AWS_ACCESS_KEY_ID=
AWS_SECRET_ACCESS_KEY=
AWS_DEFAULT_REGION=us-east-1
AWS_BUCKET=

PUSHER_APP_ID=
PUSHER_APP_KEY=
PUSHER_APP_SECRET=
PUSHER_HOST=
PUSHER_PORT=443
PUSHER_SCHEME=https
PUSHER_APP_CLUSTER=mt1

VITE_APP_NAME="\${APP_NAME}"
VITE_PUSHER_APP_KEY="\${PUSHER_APP_KEY}"
VITE_PUSHER_HOST="\${PUSHER_HOST}"
VITE_PUSHER_PORT="\${PUSHER_PORT}"
VITE_PUSHER_SCHEME="\${PUSHER_SCHEME}"
VITE_PUSHER_APP_CLUSTER="\${PUSHER_APP_CLUSTER}"
EOF
    
    print_success ".env file created"
fi

# ============================================
# STEP 6: Database Setup
# ============================================

print_info "Step 6: Setting up database..."

# Create database
mysql -u root -pLaravel@123 <<MYSQL_SCRIPT
CREATE DATABASE IF NOT EXISTS laravel_crud;
GRANT ALL PRIVILEGES ON laravel_crud.* TO 'root'@'localhost';
FLUSH PRIVILEGES;
MYSQL_SCRIPT

# Run migrations
php artisan migrate --force

print_success "Database setup complete"

# ============================================
# STEP 7: Install Dependencies
# ============================================

print_info "Step 7: Installing dependencies..."

# Install Composer dependencies
composer install --no-dev --optimize-autoloader

# Optimize Laravel
php artisan config:cache
php artisan route:cache
php artisan view:cache

# Create storage link
php artisan storage:link

print_success "Dependencies installed"

# ============================================
# STEP 8: Configure Apache Virtual Host
# ============================================

print_info "Step 8: Configuring Apache..."

# Disable default welcome page
if [ -f "/etc/httpd/conf.d/welcome.conf" ]; then
    mv /etc/httpd/conf.d/welcome.conf /etc/httpd/conf.d/welcome.conf.disabled
fi

# Create Apache virtual host configuration
cat > /etc/httpd/conf.d/laravel-site-crud.conf << APACHE_CONF
<VirtualHost *:80>
    ServerName ${PUBLIC_IP}
    ServerAdmin admin@laravel-site-crud.com
    DocumentRoot ${WEB_DIR}/public

    <Directory ${WEB_DIR}/public>
        Options Indexes FollowSymLinks
        AllowOverride All
        Require all granted
        
        # Handle Front Controller Pattern
        RewriteEngine On
        RewriteCond %{REQUEST_FILENAME} !-d
        RewriteCond %{REQUEST_FILENAME} !-f
        RewriteRule ^ index.php [L]
    </Directory>

    # Log files
    ErrorLog /var/log/httpd/laravel-site-crud-error.log
    CustomLog /var/log/httpd/laravel-site-crud-access.log combined
    
    # Security headers
    Header always set X-Content-Type-Options "nosniff"
    Header always set X-Frame-Options "SAMEORIGIN"
    Header always set X-XSS-Protection "1; mode=block"
</VirtualHost>
APACHE_CONF

# Set proper permissions
chown -R apache:apache $WEB_DIR
chmod -R 775 $WEB_DIR/storage
chmod -R 775 $WEB_DIR/bootstrap/cache

# Set SELinux context
chcon -R -t httpd_sys_rw_content_t $WEB_DIR/storage
chcon -R -t httpd_sys_rw_content_t $WEB_DIR/bootstrap/cache

# Test Apache configuration
if httpd -t; then
    print_success "Apache configuration test passed"
else
    print_error "Apache configuration test failed"
    exit 1
fi

# Restart Apache
systemctl restart httpd

print_success "Apache configured successfully"

# ============================================
# STEP 9: Create Test Files
# ============================================

print_info "Step 9: Creating test files..."

# Create PHP info test
cat > $WEB_DIR/public/test-php.php << 'TEST_PHP'
<?php
phpinfo();
TEST_PHP

# Create Laravel test
cat > $WEB_DIR/public/test-laravel.php << 'TEST_LARAVEL'
<?php
echo "<h1>Laravel E-commerce CRUD Site</h1>";
echo "<p>Server: " . $_SERVER['SERVER_SOFTWARE'] . "</p>";
echo "<p>PHP Version: " . phpversion() . "</p>";
echo "<p>Document Root: " . $_SERVER['DOCUMENT_ROOT'] . "</p>";

// Test MySQL connection
$mysqli = @new mysqli("127.0.0.1", "root", "Laravel@123", "laravel_crud");
if ($mysqli->connect_error) {
    echo "<p style='color: red;'>MySQL Connection Failed: " . $mysqli->connect_error . "</p>";
} else {
    echo "<p style='color: green;'>MySQL Connection Successful!</p>";
    $mysqli->close();
}

echo "<hr>";
echo "<h3>Quick Links:</h3>";
echo "<ul>";
echo "<li><a href='/products'>View Products</a></li>";
echo "<li><a href='/products/create'>Add New Product</a></li>";
echo "</ul>";
TEST_LARAVEL

print_success "Test files created"

# ============================================
# STEP 10: Final Setup
# ============================================

print_info "Step 10: Finalizing setup..."

# Create health check file
cat > $WEB_DIR/public/health.txt << HEALTH
OK
Server: ${PUBLIC_IP}
Timestamp: $(date)
HEALTH

# Create update script
cat > /usr/local/bin/update-laravel-site << 'UPDATE_SCRIPT'
#!/bin/bash
cd /var/www/laravel-site-crud
git pull origin main 2>/dev/null || echo "No git repository"
composer install --no-dev --optimize-autoloader
php artisan migrate --force
php artisan config:cache
php artisan route:cache
php artisan view:cache
systemctl restart httpd
echo "Update completed at $(date)"
UPDATE_SCRIPT

chmod +x /usr/local/bin/update-laravel-site

print_success "Final setup complete"

# ============================================
# DEPLOYMENT COMPLETE
# ============================================

echo ""
echo "=========================================="
echo "  DEPLOYMENT COMPLETED SUCCESSFULLY!"
echo "=========================================="
echo ""
echo "🎉 Your Laravel E-commerce CRUD site is now deployed!"
echo ""
echo "📋 Access Information:"
echo "   Main Site:       http://${PUBLIC_IP}"
echo "   Products CRUD:   http://${PUBLIC_IP}/products"
echo "   PHP Test:        http://${PUBLIC_IP}/test-php.php"
echo "   Laravel Test:    http://${PUBLIC_IP}/test-laravel.php"
echo "   Health Check:    http://${PUBLIC_IP}/health.txt"
echo ""
echo "🔑 Database Information:"
echo "   Database:        laravel_crud"
echo "   Username:        root"
echo "   Password:        Laravel@123"
echo ""
echo "📁 Project Location:"
echo "   /var/www/laravel-site-crud"
echo ""
echo "📊 Log Files:"
echo "   Apache Error:    /var/log/httpd/laravel-site-crud-error.log"
echo "   Apache Access:   /var/log/httpd/laravel-site-crud-access.log"
echo "   Laravel Logs:    /var/www/laravel-site-crud/storage/logs/laravel.log"
echo ""
echo "⚡ Quick Commands:"
echo "   Restart Apache:  sudo systemctl restart httpd"
echo "   View Logs:       sudo tail -f /var/log/httpd/laravel-site-crud-error.log"
echo "   Update Site:     sudo update-laravel-site"
echo ""
echo "⚠️  Next Steps:"
echo "   1. Visit http://${PUBLIC_IP}/products to verify"
echo "   2. Add your first product"
echo "   3. Remove test files:"
echo "      rm /var/www/laravel-site-crud/public/test-*.php"
echo "   4. Consider setting up SSL/TLS certificate"
echo ""
echo "=========================================="