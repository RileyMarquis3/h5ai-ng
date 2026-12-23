# The build output is platform independent, so build it once on the host platform.
FROM --platform=$BUILDPLATFORM node:26.15.0-alpine3.25 AS build
WORKDIR /src
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
RUN npm run build && node test/bundle.js

FROM alpine:3.25
LABEL maintainer="Deokgyu Yang <secugyu@gmail.com>" \
      description="h5ai with Nginx & PHP 8.5.14+ based on Alpine Linux 3.25."

RUN apk add --no-cache \
    nginx bash bash-completion supervisor tzdata shadow logrotate \
    'php85>=8.5.14' php85-fpm php85-session php85-json php85-xml php85-mbstring php85-exif \
    php85-intl php85-gd php85-pecl-imagick php85-zip \
    ffmpeg imagemagick imagemagick-pdf zip apache2-utils patch

# Environments
ENV PUID=911
ENV PGID=911
ENV TZ='Asia/Seoul'
ENV HTPASSWD='false'
ENV HTPASSWD_USER='guest'
ENV HTPASSWD_PW=''

# Copy configuration files
# init.sh copies the defaults to /config and links http.d/h5ai.conf to the copy
COPY docker/h5ai.conf /etc/nginx/h5ai.conf.default
COPY docker/php_set_timezone.ini /etc/php85/conf.d/00_timezone.ini
COPY docker/php_set_jit.ini /etc/php85/conf.d/00_jit.ini
COPY docker/php_set_memory_limit.ini /etc/php85/conf.d/00_memlimit.ini
COPY docker/supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY --chmod=0755 docker/logs.sh /usr/local/bin/h5ai-logs

# Copy h5ai; it lives outside the served /h5ai root, so tell PHP where the root is
# init.sh handles it like the Nginx default; nginx serves /usr/share/h5ai, so the default stays outside that
COPY --from=build /src/build/_h5ai /usr/share/h5ai-default/_h5ai
RUN echo 'env[H5AI_ROOT_PATH] = /h5ai' >> /etc/php85/php-fpm.d/www.conf
RUN echo 'env[H5AI_THEMES_PATH] = /config/themes' >> /etc/php85/php-fpm.d/www.conf
# send PHP errors to the container log
RUN sed -i '/^\[www\]$/a catch_workers_output = yes' /etc/php85/php-fpm.d/www.conf \
    && sed -i '/^\[www\]$/a php_admin_value[error_log] = /proc/self/fd/2' /etc/php85/php-fpm.d/www.conf \
    && sed -i '/^\[www\]$/a php_admin_flag[log_errors] = on' /etc/php85/php-fpm.d/www.conf

# Preserve the paths and container log streams used by saved configurations.
RUN rm /etc/nginx/http.d/default.conf \
    && mkdir -p /usr/share/nginx \
    && cp -a /var/lib/nginx/html /usr/share/nginx/html \
    && ln -sf /dev/stdout /var/log/nginx/access.log \
    && ln -sf /dev/stderr /var/log/nginx/error.log

# Add shell script, patch files
ADD docker/init.sh /
ADD docker/h5ai.conf.htpasswd.patch /
# Set entry point file permission
RUN chmod a+x /init.sh

EXPOSE 80
VOLUME [ "/config", "/h5ai" ]
STOPSIGNAL SIGQUIT
ENTRYPOINT [ "/init.sh" ]
