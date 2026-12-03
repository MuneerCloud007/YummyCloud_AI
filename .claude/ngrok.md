# RUBAG – one domain, HTTP (80) and HTTPS (443) both serve the same routes.
#   /auth|rest|storage|realtime|functions|graphql/v1/  -> Supabase gateway  127.0.0.1:8000
#   /yummyAi/...  (prefix stripped)                    -> YummyCloud AI     127.0.0.1:6060
#   everything else                                    -> RUBAG app         127.0.0.1:8080
# Supabase Studio is NOT exposed (only the API paths are proxied).

# Log format: shows http/https and which backend handled each request
log_format rubag '$remote_addr [$time_local] $scheme "$request" '
                 'status=$status upstream=$upstream_addr '
                 'time=$request_time up_time=$upstream_response_time';

# WebSocket: send "Connection: upgrade" only when the client asks for it
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

# ===================== HTTPS (443) =====================
server {
    listen [::]:443 ssl ipv6only=on; # managed by Certbot
    listen 443 ssl; # managed by Certbot
    server_name rubag-app.switzerlandnorth.cloudapp.azure.com;

    ssl_certificate /etc/letsencrypt/live/rubag-app.switzerlandnorth.cloudapp.azure.com/fullchain.pem; # managed by Certbot
    ssl_certificate_key /etc/letsencrypt/live/rubag-app.switzerlandnorth.cloudapp.azure.com/privkey.pem; # managed by Certbot
    include /etc/letsencrypt/options-ssl-nginx.conf; # managed by Certbot
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem; # managed by Certbot

    access_log /var/log/nginx/rubag-access.log rubag;
      error_log  /var/log/nginx/rubag-error.log;

    client_max_body_size 50m;

    # ---- Supabase API (backend) ----
    location ~ ^/(auth|rest|storage|realtime|functions|graphql)/v1/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
        proxy_buffering off;
        proxy_request_buffering off;
    }

    # ---- YummyCloud AI (Bun app on 6060), served under /yummyAi ----
    # Trailing "/" in proxy_pass strips the /yummyAi prefix: /yummyAi/verify -> app /verify
    location = /yummyAi {
        return 301 /yummyAi/;
    }
    location ^~ /yummyAi/ {
        proxy_pass http://127.0.0.1:6060/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Prefix /yummyAi;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
    }

    # ---- RUBAG app (frontend) ----
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}


# ===================== HTTP (80) – same routes, no redirect =====================
server {
    listen 80;
    listen [::]:80;
    server_name rubag-app.switzerlandnorth.cloudapp.azure.com;

    access_log /var/log/nginx/rubag-access.log rubag;
    error_log  /var/log/nginx/rubag-error.log;

    client_max_body_size 50m;

    # Let's Encrypt renewal
    location /.well-known/acme-challenge/ {
        root /var/www/html;
    }

    # ---- Supabase API (backend) ----
    location ~ ^/(auth|rest|storage|realtime|functions|graphql)/v1/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
        proxy_buffering off;
        proxy_request_buffering off;
    }


    # ---- YummyCloud AI (Bun app on 6060), served under /yummyAi ----
    # Trailing "/" in proxy_pass strips the /yummyAi prefix: /yummyAi/verify -> app /verify
    location = /yummyAi {
        return 301 /yummyAi/;
    }
    location ^~ /yummyAi/ {
        proxy_pass http://127.0.0.1:6060/;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Prefix /yummyAi;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
    }

    # ---- RUBAG app (frontend) ----
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
    }
}
