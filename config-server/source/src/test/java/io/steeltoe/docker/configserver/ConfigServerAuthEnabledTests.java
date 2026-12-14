package io.steeltoe.docker.configserver;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * With {@code auth.enabled=true}, {@code BasicOrNoAuthConfig} wires the HTTP Basic
 * security chain plus an in-memory user. This verifies that custom logic end to end:
 * unauthenticated requests are rejected and valid credentials are accepted. The health
 * endpoint is the exception: the image's Docker health check calls it without credentials.
 */
@SpringBootTest(
        webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT,
        properties = {
                "auth.enabled=true",
                "auth.username=tester",
                "auth.password=secret",
                "spring.cloud.config.server.health.enabled=false",
                "spring.cloud.config.server.git.cloneOnStart=false"
        })
class ConfigServerAuthEnabledTests {

    @Value("${local.server.port}")
    private int port;

    @Test
    void rejectsRequestsWithoutCredentials() throws Exception {
        HttpResponse<String> response = get("/application/default", null, null);

        assertThat(response.statusCode()).isEqualTo(401);
    }

    @Test
    void allowsHealthCheckWithoutCredentials() throws Exception {
        HttpResponse<String> response = get("/actuator/health", null, null);

        assertThat(response.statusCode()).isEqualTo(200);
        assertThat(response.body()).contains("UP");
    }

    @Test
    void acceptsRequestsWithValidCredentials() throws Exception {
        HttpResponse<String> response = get("/actuator/health", "tester", "secret");

        assertThat(response.statusCode()).isEqualTo(200);
        assertThat(response.body()).contains("UP");
    }

    // The JDK HTTP client keeps these tests independent of which Spring test client
    // modules a given Spring Boot version puts on the classpath.
    private HttpResponse<String> get(String path, String username, String password) throws Exception {
        HttpRequest.Builder request = HttpRequest.newBuilder(URI.create("http://localhost:" + port + path));
        if (username != null) {
            String credentials = Base64.getEncoder().encodeToString((username + ":" + password).getBytes(StandardCharsets.UTF_8));
            request.header("Authorization", "Basic " + credentials);
        }
        return HttpClient.newHttpClient().send(request.GET().build(), HttpResponse.BodyHandlers.ofString());
    }
}
