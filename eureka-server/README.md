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

## Dashboard assets (temporary)

`spring-cloud-netflix-eureka-server` 5.1.0 was published with a broken dashboard script and stylesheet ([spring-cloud-netflix#4637](https://github.com/spring-cloud/spring-cloud-netflix/issues/4637)). Until a fixed version is used, the image replaces them with the files from version 5.0.4, in `customizations/overlay/src/main/resources/static/eureka/`.

To undo this when moving to 5.1.1 or later: delete that `static` directory and the two matching lines in `.gitattributes`, then regenerate with `update-project.ps1`. `eureka-server/smoke-test.ps1` checks that the assets are intact and should stay.
