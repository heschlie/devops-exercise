# ============================================================
# Stage 1: Build
# ============================================================
# eclipse-temurin is the official OpenJDK distribution from the
# Adoptium project. The JDK variant is required for compilation.
FROM eclipse-temurin:11-jdk-jammy AS build

WORKDIR /workspace

# Copy the Gradle wrapper and dependency definitions before any source.
# Docker caches each layer; as long as these files don't change, the
# expensive dependency-download step is served from cache on rebuilds.
COPY gradlew .
COPY gradle/ gradle/
COPY build.gradle.kts settings.gradle.kts ./

RUN chmod +x gradlew \
    && ./gradlew dependencies --no-daemon --console=plain

# Copy source code and build the fat JAR.
COPY src/ src/
RUN ./gradlew bootJar --no-daemon --console=plain

# Extract the layered JAR produced by Spring Boot's bootJar task.
# Spring Boot 2.3+ writes layers in order of change frequency:
#   1. dependencies          – third-party libs (changes rarely)
#   2. spring-boot-loader    – Spring Boot loader classes (changes rarely)
#   3. snapshot-dependencies – snapshot libs (changes occasionally)
#   4. application           – compiled application code (changes every build)
# Splitting them into separate COPY instructions in the final stage lets
# Docker reuse cached layers for the lower layers on most deployments.
RUN java -Djarmode=layertools \
         -jar build/libs/*.jar \
         extract \
         --destination extracted


# ============================================================
# Stage 2: Runtime
# ============================================================
# gcr.io/distroless/java11-debian11 contains only the JRE and its
# minimal OS dependencies — no shell, no package manager, no utilities.
# The :nonroot tag configures the image to run as uid 65532 ("nonroot")
# and is the recommended variant for production workloads.
FROM gcr.io/distroless/java11-debian11:nonroot

WORKDIR /app

# Copy each extracted layer individually so Docker can cache them
# independently. Dependencies (the lowest layer) will be reused across
# nearly every build; only the application layer changes each release.
COPY --from=build --chown=nonroot:nonroot /workspace/extracted/dependencies/ ./
COPY --from=build --chown=nonroot:nonroot /workspace/extracted/spring-boot-loader/ ./
COPY --from=build --chown=nonroot:nonroot /workspace/extracted/snapshot-dependencies/ ./
COPY --from=build --chown=nonroot:nonroot /workspace/extracted/application/ ./

# Be explicit about the user even though :nonroot already sets it.
# This makes the intent clear and satisfies container security scanners.
USER nonroot

# Document the port the application listens on. This does not publish the
# port — that is the responsibility of the container runtime / orchestrator.
EXPOSE 8080

# Start the application using Spring Boot's JarLauncher, which knows how
# to locate classes and resources from an exploded layered JAR directory.
#
# JVM flags explained:
#   UseContainerSupport   – honour cgroup CPU/memory limits (default in JDK 11,
#                           listed explicitly for clarity and documentation)
#   MaxRAMPercentage=75.0 – cap the heap at 75% of the container's memory limit,
#                           leaving headroom for off-heap (Metaspace, NIO, etc.)
#   ExitOnOutOfMemoryError – crash immediately on OOM so the orchestrator can
#                            restart the container rather than letting it limp along
#   security.egd          – redirect entropy to /dev/./urandom to avoid blocking
#                           during Tomcat startup in environments with limited entropy
ENTRYPOINT ["java", \
    "-XX:+UseContainerSupport", \
    "-XX:MaxRAMPercentage=75.0", \
    "-XX:+ExitOnOutOfMemoryError", \
    "-Djava.security.egd=file:/dev/./urandom", \
    "org.springframework.boot.loader.JarLauncher"]
