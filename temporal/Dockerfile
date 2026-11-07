FROM temporalio/auto-setup:1.29.7

# psql for railway-entrypoint.sh, which moves pre-1.29 deploys of this
# template off standard visibility (see the script).
USER root
RUN apk add --no-cache postgresql16-client
COPY --chmod=0755 railway-entrypoint.sh /etc/temporal/railway-entrypoint.sh
USER temporal

# Railway has no bind mounts — bake in the dynamicconfig file the upstream
# compose stack mounts from the dittofeed repo. prod.yaml is intentionally
# empty (upstream ships it empty); auto-setup only requires that it exists.
COPY dynamicconfig/prod.yaml /etc/temporal/config/dynamicconfig/prod.yaml

ENV DYNAMIC_CONFIG_FILE_PATH=config/dynamicconfig/prod.yaml
ENTRYPOINT ["/etc/temporal/railway-entrypoint.sh"]
CMD ["autosetup"]
