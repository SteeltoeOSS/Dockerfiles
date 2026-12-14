package io.steeltoe.docker.configserver;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Default configuration: {@code auth.enabled=false}, so {@code BasicOrNoAuthConfig}
 * wires the permit-all security chain. The config-server health contributor is
 * disabled here so the test never reaches out to the configured git repository.
 */
@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT,
        properties = {
                "spring.cloud.config.server.health.enabled=false",
                "spring.cloud.config.server.git.cloneOnStart=false"
        })
class ConfigServerTests {

    @Value("${local.server.port}")
    private int port;

    @Test
    void contextLoads() {
    }

    @Test
    void healthIsOpenWhenAuthDisabled() throws Exception {
        HttpResponse<String> response = get("/actuator/health");

        assertThat(response.statusCode()).isEqualTo(200);
        assertThat(response.body()).contains("UP");
    }

    // The JDK HTTP client keeps these tests independent of which Spring test client
    // modules a given Spring Boot version puts on the classpath.
    private HttpResponse<String> get(String path) throws Exception {
        HttpRequest.Builder request = HttpRequest.newBuilder(URI.create("http://localhost:" + port + path));
        return HttpClient.newHttpClient().send(request.GET().build(), HttpResponse.BodyHandlers.ofString());
    }
}
