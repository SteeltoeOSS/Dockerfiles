# steeltoe.azurecr.io/eureka-server

Image for SteeltoeOSS local development with [Spring Cloud Eureka Server](https://cloud.spring.io/spring-cloud-netflix/reference/html).

## Running

```shell
docker run --rm -it --pull=always -p 8761:8761 --name steeltoe-eureka steeltoe.azurecr.io/eureka-server
```

## Health check

The image includes a Docker `HEALTHCHECK` that requests `/actuator/health` on port 8761, so `docker compose up --wait` and `depends_on: condition: service_healthy` work without a `healthcheck:` in the compose file. If you change the port with `--server.port`, set the `THC_PORT` environment variable to the same value.

## Resources

| Path | Description |
| ---- | ----------- |
| / | Service registration listing |
| /eureka/apps | Registration metadata |
| /actuator/health | Health check |
