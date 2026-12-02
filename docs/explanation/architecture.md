# 🏗️ The Tech Stack (16 LDM Orchestrated Extensions)

## 🎨 Branding & UI

- **`ecopulse-theme`**: Shared foundational CSS and component logic (the "Engine").
- **`ecopulse-brand`**: Entity-specific **themeCSS** for the EcoPulse data/grid visual identity.
- **`veridian-brand`**: Entity-specific **themeCSS** for the City of Veridian civic identity.
- **`ecopulse-favicon`**: Professional SVG branding for the EcoPulse browser tab.
- **`veridian-favicon`**: Professional SVG branding for the City of Veridian browser tab.
- **`ecopulse-spritemap`**: Custom SVG iconography (`leaf`, `bolt`, `map-marker`).
- **`ecopulse-custom-element-vanilla`**: A lightweight, frontend-only custom element.

## 📊 Intelligence & Logic

- **`ecopulse-grid-map`**: A React-based Energy Grid Monitor with live status pulses and Headless API integration.
- **`ecopulse-impact-calculator`**: A React widget calculating real-time CO2 savings from `GreenInitiative` data.

On the sites they appear inside the `grid-monitor` and `impact-calculator` fragments. A custom element tag in fragment HTML defines nothing on its own, so each fragment loads its client extension's `main.js` and `assets/index.css` from `/o/<client extension>/`. `grid-monitor` passes its `microserviceUrl` configuration to the element, which is how LDM (`.ldm/fragment-overrides.json`) points it at the routed microservice.

- **`ecopulse-object-action`**: A Node.js backend that validates and enriches sustainability data.
- **`ecopulse-workflow-action`**: Handles automated city approval steps via "Machine Approver" logic.
- **`ecopulse-microservice`**: A Node.js service providing "Advanced Metrics" (Efficiency, Carbon Intensity) to the grid.
- **`ecopulse-headless-auth`**: Demonstrates secure Headless API communication via OAuth2.

## 🚀 Data & Site Provisioning

- **`ecopulse-batch`**: Deploys localized `GreenInitiative` and `EnergySector` schemas with multi-language seed data.
- **`ecopulse-site-initializer`**: Orchestrates the "EcoPulse Smart City" initiative site.
- **`veridian-site-initializer`**: Orchestrates the "City of Veridian" municipal portal (applied to the default **L_GUEST** site).

## 📐 Implementation Standards

To ensure demo reliability, all assets follow strict Liferay DXP 2026.q1 LTS conventions:

- **Site Initializer**: Uses versioned `externalReferenceCode` paths and standardized `group/` folder structures for fragments and documents.
- **Brand Separation**: Entities (Veridian, EcoPulse) share the `ecopulse-theme` core but use dedicated **themeCSS** extensions to control their unique branding via SASS variable overrides.
- **Metadata**: Unified ERC and Article ID management to prevent collision-based deployment failures.

### 🧩 Meridian Low-Code Framework

The project utilizes the Liferay Meridian pattern for site orchestration and fragment development:

- **Site Initializer**: Modular recursive structure in `site-initializer/` for Fragments, Documents, and Style Books.
- **Fragments**: Standardized `group` collections using Clay CSS for a native Liferay UI.
- **Dynamic Wiring**: Content assets are linked via ERC tokens, ensuring zero-configuration deployment across environments.

<!-- markdownlint-disable MD049 -->

---

_Last Updated: 2026-12-02_ | _Last Reviewed: 2026-12-02_
