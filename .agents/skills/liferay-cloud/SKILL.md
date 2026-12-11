---
name: liferay-cloud
description: Activate this skill whenever modifying LCP.json files, configuring Docker deployments, or tuning memory for Liferay Cloud.
---

# Liferay Cloud (LCP.json) Standards

To ensure compatibility with the **Liferay Docker Manager (LDM)** and real Liferay Cloud environments, all `LCP.json` files must be **explicit**.

### Kind & Scaling

- **Jobs**: Use for `batch` and `siteInitializer`. Set `kind: "Job"`.
- **Deployments**: Use for all other extensions. Set `kind: "Deployment"`.
- **Scaling**: For sample assets, always default to `scale: 1`.

### Port Mapping

- **Frontend (Caddy)**: `targetPort: 80`.
- Backend (Node.js): `targetPort: 3001-3004`.
- **Backend services**: include an explicit `ports` array with `external: true` matching the `targetPort`.
  _Note: Ensure the Dockerfile EXPOSE matches the LCP targetPort._
- **Static extensions** (theme, brand, favicon, custom elements, spritemap): leave `ports` out or empty. A non-empty `ports` array makes LDM keep a separate Caddy container for the extension instead of serving the zip from Liferay (LDM-#2534), and port 80 collides locally. Since LDM v2.27.2, its validator no longer warns about the missing external port for these ([LDM-#2607](https://github.com/peterrichards-lr/liferay-docker-manager/issues/2607)); an older LDM still warns "loadBalancer defined but no ports are marked as 'external: true'", and that warning can be ignored.
- **Probes**: every backend service defines a `readinessProbe` and a `livenessProbe` (`httpGet` on its `/ready` route and `targetPort`). LDM turns them into the container's Docker healthcheck. Without them the container gets no healthcheck, so a hung service still counts as running.

### Memory Management

- **Target**: 50MB (Hard-gate).
- **Learning**: Liferay Gradle plugins default Jobs to 300MB. We must explicitly override this in the root of the extension folder to keep the demo environment lean.
- **Node services**: start the server directly with `CMD ["node", "server.js"]`, never `CMD ["npm", "start"]`. Under `npm start`, the npm process stays resident beside Node in the same 50MB cgroup, and a start-up spike gets the container OOM-killed (#46). Running Node directly also lets `SIGTERM` reach it, because npm isn't PID 1.
- **Locally (LDM)**: LDM applies `memory` as a hard Docker limit with no extra swap (since v2.27.4, as on Liferay Cloud) and never changes the value. If an extension is killed for running out of memory, `ldm run` names it, its LCP.json and the limit, and `ldm doctor` shows a failing "Extension Memory" row. The E2E Boot Test logs each service's peak: the Node services peak at about 30–35 MiB, so 50 still has headroom.

<!-- markdownlint-disable MD049 -->

---

_Last Updated: 2026-12-11_ | _Last Reviewed: 2026-12-11_
