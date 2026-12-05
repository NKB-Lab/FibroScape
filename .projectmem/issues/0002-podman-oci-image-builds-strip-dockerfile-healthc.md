# #0002 Podman OCI image builds strip Dockerfile HEALTHCHECK instructions, causing compose depends_on service_healthy to fail with: container fibroscape-frontend had unexpected health status ''

- 2026-12-05T08:58:47Z `issue`: Podman OCI image builds strip Dockerfile HEALTHCHECK instructions, causing compose depends_on service_healthy to fail with: container fibroscape-frontend had unexpected health status '' [docker-compose.yml]
- 2026-12-05T08:58:47Z `fix`: Added explicit healthcheck blocks to api and frontend services in docker-compose.yml so healthchecks work on both Podman OCI builds and Docker Engine [docker-compose.yml]
