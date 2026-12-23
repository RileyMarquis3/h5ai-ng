#!/usr/bin/env bash

: "${TZ:=Asia/Seoul}"
export TZ

msg() {
    echo -E "$1"
}

# Display environment variables
echo -e "Variables:
\\t- PUID=${PUID}
\\t- PGID=${PGID}
\\t- TZ=${TZ}
\\t- HTPASSWD=${HTPASSWD}
\\t- HTPASSWD_USER=${HTPASSWD_USER}"

msg "Prepare service logs..."
h5ai-logs prepare || exit $?

sed -i 's#^;error_log = log/php85/error.log#error_log = /proc/self/fd/2#' /etc/php85/php-fpm.conf

msg "Configure timezone for PHP..."
printf '[Date]\ndate.timezone="%s"\n' "$TZ" > /etc/php85/conf.d/00_timezone.ini

msg "Make config directories..."
mkdir -p /config/{nginx,h5ai}
if [ -L /config/themes ] || ! mkdir -p /config/themes || [ ! -d /config/themes ]; then
    msg "ERROR: /config/themes must be a directory, not a symlink."
    exit 1
fi

msg "Add dummy user for better handle permission..."
useradd -u 911 -U -d /config -s /bin/false abc && usermod -G users abc
groupmod -o -g "$PGID" abc
usermod -o -u "$PUID" abc

# Locations of configuration files
default_nginx="/etc/nginx/h5ai.conf.default"
default_h5ai="/usr/share/h5ai-default/_h5ai"
link_nginx="/etc/nginx/http.d/h5ai.conf"
link_h5ai="/usr/share/h5ai/_h5ai"
conf_nginx="/config/nginx/h5ai.conf"
conf_h5ai="/config/h5ai/_h5ai"
conf_htpwd="/config/nginx/.htpasswd"
options_file="/private/conf/options.json"
# options.json may be a restored older copy, so the version comes from the application code
version_file="/public/js/scripts.js"

msg "Check configuration files for Nginx..."
if [ ! -f "$conf_nginx" ]; then
    msg "Copy original setup files to /config folder..."
    # older images could leave a link to itself here
    rm -f "$conf_nginx"
    cp -af "$default_nginx" "$conf_nginx"
else
    msg "User setup files found: $conf_nginx"

    # Configurations saved by older images let nginx serve /_h5ai/private/
    # (options.json holds the admin password hash; the .htaccess guard is Apache-only)
    if grep -q '^    location /_h5ai/ {$' "$conf_nginx" || ! grep -q '_h5ai/private/' "$conf_nginx"; then
        if ! grep -q '^        root /usr/share/h5ai/;$' "$conf_nginx"; then
            msg "ERROR: $conf_nginx does not deny /_h5ai/private/ and is too customized to update."
            msg "Use 'location ^~ /_h5ai/' with a nested 'location ^~ /_h5ai/private/ { deny all; }', or remove the file to get the current default."
            exit 1
        fi
        msg "Deny /_h5ai/private/ in the saved Nginx configuration..."
        cp "$conf_nginx" "/config/$(date '+%Y%m%d_%H%M%S')_h5ai.conf.bak"
        awk '
            $0 == "    location /_h5ai/ {" { $0 = "    location ^~ /_h5ai/ {" }
            { print }
            $0 == "        root /usr/share/h5ai/;" && !done && !has_private {
                print ""
                print "        location ^~ /_h5ai/private/ {"
                print "            deny all;"
                print "        }"
                done = 1
            }
        ' has_private="$(grep -c '_h5ai/private/' "$conf_nginx")" "$conf_nginx" > "$conf_nginx.tmp"
        cat "$conf_nginx.tmp" > "$conf_nginx" && rm "$conf_nginx.tmp"
    fi
fi
ln -sfn "$conf_nginx" "$link_nginx"

msg "Check configuration files for h5ai..."
if [ ! -d "$conf_h5ai" ]; then
    msg "Copy original setup files to /config folder..."
    # older images could leave a link to itself here
    rm -f "$conf_h5ai"
    cp -arf "$default_h5ai" "$conf_h5ai"
else
    msg "User setup files found: $conf_h5ai"

    msg "Check if h5ai version updated..."
    new_ver=$(head -n 1 $default_h5ai$version_file | awk '{print $3}' | sed 's/[^0-9.]//g')
    pre_ver=$(head -n 1 $conf_h5ai$version_file | awk '{print $3}' | sed 's/[^0-9.]//g')
    if [ "$new_ver" != "$pre_ver" ] && [ "$(printf '%s\n' "$pre_ver" "$new_ver" | sort -V | tail -n 1)" = "$new_ver" ]; then
		msg "New version detected. Make existing options.json backup file..."
		options_bak="/config/$(date '+%Y%m%d_%H%M%S')_options.json.bak"
		cp $conf_h5ai$options_file "$options_bak"

		msg "Remove existing h5ai files..."
		rm -rf $conf_h5ai

		msg "Copy the new version and keep the existing options.json..."
		cp -arf "$default_h5ai" "$conf_h5ai"
		cp "$options_bak" $conf_h5ai$options_file
	fi
fi
mkdir -p "$(dirname "$link_h5ai")"
ln -sfn "$conf_h5ai" "$link_h5ai"

msg "Set permission for caching..."
chmod -R 777 $conf_h5ai/public/cache
chmod -R 777 $conf_h5ai/private/cache

# If an user wants to set htpasswd
if [ "$HTPASSWD" = "true" ]; then
    if [ ! -f "$conf_htpwd" ]; then
        msg "Create an authenticate account for h5ai website..."

        if [ -z "$HTPASSWD_PW" ]; then
            msg "Please enter a password for user $HTPASSWD_USER"

            # Create a new htpasswd file with user's entered password
            htpasswd -c "$conf_htpwd" "$HTPASSWD_USER"
        else
            # Create a new htpasswd file with environment variables
            htpasswd -b -c "$conf_htpwd" "$HTPASSWD_USER" "$HTPASSWD_PW"
        fi
    else
        msg "User setup files found: $conf_htpwd"
    fi

    # Patch Nginx server instance
    if [ "$( grep -rni "auth" /config/nginx/h5ai.conf | wc -l )" -eq 0 ]; then
        patch -p1 /config/nginx/h5ai.conf -i /h5ai.conf.htpasswd.patch
    fi
else
    if [ "$( grep -rni "auth" /config/nginx/h5ai.conf | wc -l )" -gt 0 ]; then
        msg "HTPASSWD not configured but Nginx server sets. Reverse the patch..."
        patch -R -p1 /config/nginx/h5ai.conf -i /h5ai.conf.htpasswd.patch
    fi
fi

msg "Fix ownership for Nginx and php-fpm..."
sed -i -E 's#^user[[:space:]]+nginx;.*#user abc;#' /etc/nginx/nginx.conf
chown abc:abc /var/lib/nginx /var/lib/nginx/tmp
sed -i "s#user = nobody.*#user = abc#g" /etc/php85/php-fpm.d/www.conf
sed -i "s#group = nobody.*#group = abc#g" /etc/php85/php-fpm.d/www.conf

msg "Set ownership to the configuration files..."
chown -R abc:abc /config

msg "Start supervisord..."
exec supervisord -c /etc/supervisor/conf.d/supervisord.conf
