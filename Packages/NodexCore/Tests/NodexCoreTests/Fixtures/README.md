Captured 29 Nov 2026 on a Mac (colima). Not edited.

- podman-*: podman version 6.2.0, rootful, inside `docker run --privileged quay.io/podman/stable`; container nx-a (alpine, bridge network, compose labels, one wget).
- docker-*: Docker server 29.5.2 client 29.10.0; container nx-d (alpine, compose labels, one wget and a 20 MiB direct write).
- Commands: `<bin> ps -a --format '{{json .}}'` and `<bin> stats --no-stream --format '{{json .}}'`.
