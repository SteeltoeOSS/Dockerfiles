# steeltoe.azurecr.io/spring-boot-admin

Image for SteeltoeOSS local development with <https://github.com/codecentric/spring-boot-admin>.

## Running

```shell
docker run --publish 9099:9099 steeltoe.azurecr.io/spring-boot-admin
```

## Health check

The image includes a Docker `HEALTHCHECK` that requests `/` on port 9099, so `docker compose up --wait` and `depends_on: condition: service_healthy` work without a `healthcheck:` in the compose file. If you change the port with `--server.port`, set the `THC_PORT` environment variable to the same value.
