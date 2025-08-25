FROM busybox AS builder
RUN mkdir -p /data \
 && dd if=/dev/zero of=/data/500m bs=5M count=100 \
 && printf "sup dudes i'm working\n" > /data/index.html

FROM nginx:alpine
COPY --from=builder /data/index.html /usr/share/nginx/html/index.html
COPY --from=builder /data/500m /usr/share/nginx/html/500m

# Add health endpoint - simple JSON file
RUN echo '{"status":"healthy","ready":true}' > /usr/share/nginx/html/health

# Create a simple startup wrapper
RUN echo '#!/bin/sh' > /startup.sh && \
    echo '# Log with timestamp when we start' >> /startup.sh && \
    echo 'echo "$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ) Starting nginx..."' >> /startup.sh && \
    echo '' >> /startup.sh && \
    echo '# Start nginx in background' >> /startup.sh && \
    echo 'nginx -g "daemon off;" &' >> /startup.sh && \
    echo 'NGINX_PID=$!' >> /startup.sh && \
    echo '' >> /startup.sh && \
    echo '# Give nginx a moment to start' >> /startup.sh && \
    echo 'sleep 1' >> /startup.sh && \
    echo '' >> /startup.sh && \
    echo '# Signal we are ready (this is what the monitoring script looks for)' >> /startup.sh && \
    echo 'echo "$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ) APPLICATION_READY"' >> /startup.sh && \
    echo '' >> /startup.sh && \
    echo '# Keep nginx running' >> /startup.sh && \
    echo 'wait $NGINX_PID' >> /startup.sh

RUN chmod +x /startup.sh
CMD ["/startup.sh"]