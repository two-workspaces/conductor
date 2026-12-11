# Conductor OSS on Railway: the official image (server + UI), pinned, with a login in front.
# Conductor has no authentication of its own; railway-entrypoint.sh puts the image's own nginx
# with basic auth on the public port and keeps the API's port 8080 to the private network.
FROM conductoross/conductor:3.34.11

ENV CONDUCTOR_VERSION=3.34.11 \
    PORT=5000

COPY --chmod=755 railway-entrypoint.sh /opt/railway/railway-entrypoint.sh
COPY railway.properties /opt/railway/railway.properties

# Uploaded task files; the template mounts a volume at /data.
RUN mkdir -p /data/files

ENTRYPOINT ["/bin/sh", "/opt/railway/railway-entrypoint.sh"]
CMD []
