# Custom ERPNext image bundling Frappe CRM + Frappe Webshop (E Commerce).
#
# Extends the pinned upstream image (v16.30.0) with extra apps so they're
# present on every pod (apps/ is not on a PVC in this chart, so apps must live
# in the image). `bench install-app <app>` + `bench migrate` are run separately,
# after the rollout, against the live site.
#
# Apps bundled:
#   * CRM (Frappe CRM) — the Glia fork's v1.x branch carrying the assign_to fix
#     (use public add() instead of removed private _add()), pending upstream
#     merge of frappe/crm#2581. v1.x (not develop/v2) for Frappe 16 compat.
#   * Webshop (frappe/webshop, version-16) — the E Commerce app extracted out
#     of core erpnext in v15+. Provides Website Item, Webshop/E Commerce
#     Settings, and Shopping Cart (needed for the Shopify -> ERPNext shop
#     migration). Without it, the catalog sync imports Items/Prices only and
#     skips storefront publishing. Depends on the Payments app.
#   * Payments (frappe/payments, version-16) — payment gateway plumbing,
#     extracted from core frappe in v15+. Required by Webshop.
#   * Glia Email Builder (GliaX/erpnext-glia-email-builder) — the block-based WYSIWYG
#     donor email builder. Fetched from its own repository and pinned to a tag.
#   * Glia Guest Checkout (GliaX/erpnext-glia-guest-checkout) — cookie-scoped guest cart
#     and checkout that creates Sales Order + Payment Request without login.
#     Pinned to a release tag (GUEST_CHECKOUT_REF); bump it to ship a new app
#     version, because the get-app layer is otherwise reused from cache.
#   * Glia Donations (GliaX/erpnext-glia-donations) — recurring monthly gifts via Stripe
#     Billing; a signed webhook writes a Donation record for each paid invoice.
#     Also pinned to a tag (DONATIONS_REF) for the same cache reason.
#   * Glia Ops (GliaX/erpnext-glia-ops) — scheduler health checks, currently the backup
#     freshness alert that emails info@glia.org when backups stop.
#
# Build (the CI workflow does this on push):
#   docker build -t ghcr.io/gliax/erpnext:v16.30.0-crm-v1.80.0-emailbuilder5-guestcheckout28-donations11-ops15-paymentsfix1-campaignpers13-checkout14 \
#     --build-arg CRM_REPO=https://github.com/GliaX/erpnext-crm \
#     --build-arg CRM_BRANCH=fix-assign-to-v1.x \
#     --build-arg EMAIL_BUILDER_REF=v1.0.4 .
FROM frappe/erpnext:v16.30.0

ARG CRM_REPO=https://github.com/GliaX/erpnext-crm
ARG CRM_BRANCH=fix-assign-to-v1.x
# Payments from the Glia fork: guest web form submissions must bind to the Web
# Form's own DocType, not the client-supplied `data.doctype`. Pending upstream:
# issue frappe/payments#276, PR #310 (minimal) and #308 (fuller rewrite). Revert
# the REPO to frappe/payments and BRANCH to version-16 once a fixed release is
# published.
ARG PAYMENTS_REPO=https://github.com/GliaX/erpnext-payments
ARG PAYMENTS_BRANCH=fix/web-form-accept-doctype
# Webshop from the Glia fork: adds the per-product "Sold Out" flag on Website
# Item (hide buy buttons + cart guard). Pending upstream: issue frappe/webshop#429,
# PR #430. Revert REPO to frappe/webshop and BRANCH to version-16 once merged.
ARG WEBSHOP_REPO=https://github.com/GliaX/erpnext-webshop
ARG WEBSHOP_BRANCH=feat/website-item-sold-out-v16
ARG EMAIL_BUILDER_REPO=https://github.com/GliaX/erpnext-glia-email-builder
ARG EMAIL_BUILDER_REF=v1.0.4
ARG GUEST_CHECKOUT_REPO=https://github.com/GliaX/erpnext-glia-guest-checkout
# Pinned to a release tag, not `main`: Docker reuses the cached get-app layer
# whenever the build args are unchanged, so tracking a moving branch silently
# ships stale app code (that is how 0.0.1 got rebuilt as 0.0.1 after main moved
# to 0.0.2). Bump this tag to consume a new app release.
ARG GUEST_CHECKOUT_REF=v0.2.8
ARG DONATIONS_REPO=https://github.com/GliaX/erpnext-glia-donations
ARG DONATIONS_REF=v0.3.4
ARG OPS_REPO=https://github.com/GliaX/erpnext-glia-ops
ARG OPS_REF=v0.1.15
# Per-recipient personalisation for Email Campaigns (GliaX/erpnext-campaign-personalise).
# ERPNext renders campaign templates once against the Email Group, so
# `{{ doc.first_name }}` falls back for every recipient ("Dear Friend").
# The app overrides Email Queue and re-renders each campaign message against
# its Contact, baking a signed per-recipient unsubscribe URL. Upstream issue:
# frappe/erpnext#69657. Bump the tag to consume a new release.
ARG CAMPAIGN_PERSONALISE_REPO=https://github.com/GliaX/erpnext-campaign-personalise
ARG CAMPAIGN_PERSONALISE_REF=v0.3.10
# Cache-buster: changing this value forces the get-app layers to rebuild even if
# the pinned refs alone do not invalidate BuildKit/registry cache.
ENV GLIA_BUILD_REV="2026-12-15-checkout14"

WORKDIR /home/frappe/frappe-bench

# Fetch the CRM app into apps/crm and install its Python deps. Clones, installs
# requirements, and builds assets so the app is importable. Does NOT touch site
# data (no install-app here).
RUN bench get-app "${CRM_REPO}" --branch "${CRM_BRANCH}"

# Fetch the Payments app (extracted from core frappe in v15+). Webshop imports
# `payments`, so it must be present before webshop.
RUN bench get-app "${PAYMENTS_REPO}" --branch "${PAYMENTS_BRANCH}"

# Fetch the Webshop (E Commerce) app. Same get-app flow.
RUN bench get-app "${WEBSHOP_REPO}" --branch "${WEBSHOP_BRANCH}"

# Fetch the Glia Email Builder at the tag pinned above. Keeping the app in its
# own repository keeps Helm changes independent of app releases; bump
# EMAIL_BUILDER_REF to consume a new release. This does not touch site data.
RUN bench get-app "${EMAIL_BUILDER_REPO}" --branch "${EMAIL_BUILDER_REF}"

# Guest checkout app (GliaX/erpnext-glia-guest-checkout). Adds Guest Cart doctypes and
# /guest_cart + /guest_order pages; depends on webshop + payments.
RUN bench get-app "${GUEST_CHECKOUT_REPO}" --branch "${GUEST_CHECKOUT_REF}"

# Recurring donations app (GliaX/erpnext-glia-donations). Depends on payments; writes
# Donation records from Stripe subscription invoices.
RUN bench get-app "${DONATIONS_REPO}" --branch "${DONATIONS_REF}"

# Operational health checks (GliaX/erpnext-glia-ops): scheduler job that alerts when the
# backup CronJob stops delivering. Small, dependency-free.
RUN bench get-app "${OPS_REPO}" --branch "${OPS_REF}"

# Per-recipient Email Campaign personalisation (GliaX/erpnext-campaign-personalise).
RUN bench get-app "${CAMPAIGN_PERSONALISE_REPO}" --branch "${CAMPAIGN_PERSONALISE_REF}" --skip-assets

# In a siteless image build, `bench get-app` does not always register the app in
# sites/apps.txt — and `bench build` only compiles+symlinks apps listed there.
# Register all bundled apps explicitly, then build (compiles JS/CSS bundles,
# writes the shared assets.json manifest, and creates the assets/<app> symlinks
# Frappe serves). Without this, webshop's bundles 404 and the storefront is blank.
RUN cd /home/frappe/frappe-bench \
 && touch sites/apps.txt \
 && if [ -n "$(tail -c 1 sites/apps.txt)" ]; then printf '\n' >> sites/apps.txt; fi \
 && for app in payments webshop crm glia_email_builder glia_guest_checkout glia_donations glia_ops; do \
        grep -qxF "$app" sites/apps.txt || echo "$app" >> sites/apps.txt; \
    done
RUN bench build
# Belt-and-suspenders: ensure the assets/<app> symlinks exist (bench build makes
# these, but recreate for any app that was missed).
RUN cd /home/frappe/frappe-bench \
 && for app in payments webshop crm glia_email_builder glia_guest_checkout glia_donations glia_ops; do \
        src="apps/$app/$app/public"; \
        [ -d "$src" ] && ln -sfn "$(pwd)/$src" "assets/$app" || true; \
    done
# bench build rebuilds the bundle FILES (new content hashes) but, in this setup,
# does NOT keep the shared assets/assets.json manifest in sync — so manifest
# entries can point at non-existent old-hash files (frappe/erpnext CSS 404s) and
# webshop's bundles go unregistered. Rebuild the manifest by scanning the actual
# dist bundles on disk so every <name>.bundle.{js,css} maps to the real hashed
# file, for every app, in one pass.
RUN cd /home/frappe/frappe-bench && python3 <<'PY'
import json, glob, os, re
p = 'assets/assets.json'
d = json.load(open(p))
fixed = 0
for ad in glob.glob('assets/*/'):
    app = os.path.basename(ad.rstrip('/'))
    for sub in ('js', 'css'):
        for f in glob.glob(f'{ad}dist/{sub}/*.bundle.*.{sub}'):
            m = re.match(r'(.+\.bundle)\.[^.]+\.(js|css)$', os.path.basename(f))
            if m:
                logical = f'{m.group(1)}.{m.group(2)}'
                val = f'/assets/{app}/dist/{sub}/{os.path.basename(f)}'
                if d.get(logical) != val:
                    d[logical] = val
                    fixed += 1
json.dump(d, open(p, 'w'), indent=2)
print(f'manifest rebuilt from dist bundles ({fixed} entries corrected)')
PY

# S3 client for the backup CronJob's DigitalOcean Spaces mirror (boto3 is not in
# the base image). Backups run `python3 /opt/glia-backup/spaces.py` in this image.
RUN cd /home/frappe/frappe-bench \
 && ./env/bin/pip install --no-cache-dir boto3 \
 && ./env/bin/python -c "import boto3; print('boto3', boto3.__version__)"

# Sanity: all apps present and assets collected.
RUN test -d /home/frappe/frappe-bench/apps/crm \
 && test -d /home/frappe/frappe-bench/apps/payments \
 && test -d /home/frappe/frappe-bench/apps/webshop \
 && test -d /home/frappe/frappe-bench/apps/glia_email_builder \
 && test -d /home/frappe/frappe-bench/apps/glia_guest_checkout \
 && test -d /home/frappe/frappe-bench/apps/glia_donations \
 && test -d /home/frappe/frappe-bench/apps/glia_ops \
 && test -d /home/frappe/frappe-bench/apps/campaign_personalise \
 && test -d /home/frappe/frappe-bench/assets/webshop \
 && test -d /home/frappe/frappe-bench/assets/glia_email_builder \
 && test -d /home/frappe/frappe-bench/assets/glia_guest_checkout \
 && test -f /home/frappe/frappe-bench/assets/glia_email_builder/js/email_builder/app.js \
 && test -f /home/frappe/frappe-bench/assets/glia_email_builder/css/email_builder_email.css \
 && grep -q "crm" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "payments" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "webshop" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "glia_email_builder" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "glia_guest_checkout" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "glia_donations" /home/frappe/frappe-bench/sites/apps.txt \
 && grep -q "glia_ops" /home/frappe/frappe-bench/sites/apps.txt \
 && echo "crm + payments + webshop + email builder + guest checkout + donations + ops + campaign_personalise apps present (campaign_personalise installed asset-free)"
