# Marketing assets

- `appstore/` – App Store screenshots, 6.9" iPhone (1320 × 2868). Upload in this order.
- `iap-review/paywall.png` – screenshot of the CCD2004 Pro paywall for the in-app purchase "Review Information".
- `demo/` – optional: your own photos for the screenshots (see its README).

Regenerate after a "Simulator screenshots" run:

    git fetch origin screenshots && mkdir -p /tmp/shots && git archive origin/screenshots | tar -x -C /tmp/shots
    python3 marketing/compose_appstore.py /tmp/shots marketing/appstore
