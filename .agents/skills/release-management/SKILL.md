---
name: release-management
description: Activate this skill whenever cutting a release, merging to main, or explaining/adjusting how the .ldmp package is built and published.
---

# Release Management

LDM ([liferay-docker-manager](https://github.com/peterrichards-lr/liferay-docker-manager)) downloads `releases/latest/download/ldm-cx-samples.ldmp` directly, so every release here reaches LDM users immediately. That's why releases are **deliberate**: merging to `main` does not publish anything. A release happens only when someone pushes a `v*` tag, via [`.github/workflows/package-ldmp.yml`](../../../.github/workflows/package-ldmp.yml).

### Merging to `main`

Merging builds nothing and releases nothing. Only the `E2E Tests` workflow runs. Docs and other changes can merge freely.

### Cutting a release

Cut a release only with the maintainer's agreement.

1. Pick the next `vMAJOR.MINOR.PATCH` tag. Check the latest one with `git tag --sort=-v:refname | head -1`, and use semver: bump patch for fixes, minor for new sample content, major for package-format changes that need a newer LDM.
2. Tag the commit on `main` and push the tag:

    ```bash
    git tag v1.3.4 origin/main
    git push origin v1.3.4
    ```

3. The tag push triggers the workflow:
    - **Build**: `./gradlew clean build` compiles every client extension.
    - **Package**: `tools/build-ldmp.sh` installs the LDM release pinned in `tools/lib/ldm.sh` (the verified release binary, not pip), links the built workspace into an LDM project with `ldm link --no-run`, then runs `ldm package --stateless`. Liferay is never started, so no licence is involved, and Liferay's auto-deploy can't empty `deploy/` before packaging. The result is an assets-only package (`package_kind: stateless`, LDM-#2493) that LDM deploys onto a vanilla instance, with the site initializers held in `.ldm/deferred-client-extensions/` until Liferay is healthy.
    - **Check**: `tools/check-ldmp.sh` checks the package statically (layout, `meta`, required assets, and no licence, runtime state or `scripts/` tree) and stops the release if anything is wrong, even on a tag pushed on a commit E2E never ran on.
    - **Publish**: `softprops/action-gh-release` creates a GitHub Release on the tag and uploads `ldm-cx-samples.ldmp` and `ldm-cx-samples.ldmp.sha256` as release assets.

### Re-attaching a package to an existing tag

Run the workflow manually (`workflow_dispatch`) with the required `release_tag` input. This checks out that tag, rebuilds the `.ldmp` and re-uploads it to the tag's release. Use it to fix a bad package without minting a new version. It only works for tags from v1.4.0 on: older tags have no `tools/build-ldmp.sh`, and the workflow stops with an error. To fix an older release, cut a new one.

### If you're touching this pipeline

- `tools/run-e2e.sh` builds the package with the same `build-ldmp.sh`, checks it with `tools/check-ldmp.sh` (top-level `files.tar.gz` and `meta`, the fragment zips and `.ldm/fragment-overrides.json`, no runtime state or licence; the release job runs the same check), then seeds a project with `ldm init --samples` (via `LDM_SAMPLES_PATH`). CI runs it on every PR and weekly. The seeding step uses Docker, so ask the maintainer before running it locally.
- `tools/run-e2e-boot.sh` goes further: it boots Liferay from the package as `ldm run --samples` would, waits for LDM to deploy the site initializers, and checks that the EcoPulse site and the Veridian-themed Guest site have their pages and theme, and that the fragment zips in `deploy/` became company-wide fragment collections with their fragments. Last, it checks that every CX service container is running and healthy, was never OOM-killed and never restarted, and logs each one's memory limit, current usage and cgroup peak (also saved as `service-memory.txt` in the diagnostics), for sizing LCP.json `memory`. It needs the `LIFERAY_ACTIVATION_KEY_XML` secret (staged into the throwaway project only, never packaged). The `E2E Boot Test` workflow runs it on demand: manually, or on a PR labelled `e2e-boot`. A manual run takes a `repeat` input (1–5) that boots that many times in parallel, for checking an intermittent failure; separate runs on the same ref cancel each other, so don't dispatch several. Every boot uploads an `ldm-boot-diagnostics-<boot>-attempt-<n>` artifact (Liferay log, container state, service memory, project directories, and the project's `logs/` folder, which holds LDM's thread dump when a site initializer never finishes), passing or not. A hung boot does too: the boot step runs under a 50-minute `timeout` inside the job's 60-minute limit, so the script's cleanup still collects diagnostics before the job could be killed (a slow but healthy runner can take about 40 minutes). In CI the script passes the lean heap and metaspace to `ldm run` as explicit `--jvm-args`, without LDM's lean `-XX:TieredStopAtLevel=1`: that flag caps the JIT code cache at 48 MB, and when it fills during the site initializers the EcoPulse initializer can abort silently (#40, LDM-#2669). Remove the override once LDM's lean profile stops setting the flag. Run it before any release that changes the site initializers or the LDM pin. Locally it takes over the shared Docker daemon, so ask first; `LDMP=<file>` boots an existing package. Two optional variables help locally: `LDM_E2E_TMP=<dir>` puts the throwaway project somewhere Docker can mount (with Colima, which shares only `$HOME` and `/Volumes`, use e.g. `$HOME/.ldm-e2e-tmp`), and `E2E_BOOT_HOOK=<executable>` runs extra checks while Liferay is still up, with `BASE_URL`, `PROJECT_ID` and `PROJECT_DIR` set; its exit code doesn't change the result.
- The LDM pin (`LDM_VERSION`) lives in `tools/lib/ldm.sh` and is shared by the scripts. They use an `ldm` already on PATH only if it is that exact version; otherwise they install the pin. The boot test deletes its throwaway project, including the staged key, on exit. When LDM releases a version this repo should support, bump it in its own PR.
- The `.ldmp` and `.ldmp.sha256` files are build output. Never commit them; they're only ever published as release assets.
- Keep a top-level `files.tar.gz` in the package: LDM v2.26.x reads only that member.

<!-- markdownlint-disable MD049 -->

---

_Last Updated: 2026-12-10_ | _Last Reviewed: 2026-12-10_
