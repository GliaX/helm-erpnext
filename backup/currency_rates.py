"""Materialise Bank of Canada CAD->USD rates as Currency Exchange records.

ERPNext can fetch rates on demand (Currency Exchange Settings -> frankfurter.dev), but
an on-demand fetch leaves no audit trail and silently returns "1.0" when it cannot reach
the network. This job stores the official Bank of Canada daily rate for the last few days
(and today), so sales orders, invoices and receipts always have a defensible CAD->USD rate.
Weekends/holidays carry forward the last business-day rate with its original date.
"""
import datetime
import json
import os
import urllib.request

import frappe


def boc_rates(start: str, end: str) -> dict:
    url = (
        "https://www.bankofcanada.ca/valet/observations/FXUSDCAD/json"
        f"?start_date={start}&end_date={end}"
    )
    raw = json.load(urllib.request.urlopen(url, timeout=60))
    return {
        ob["d"]: float(ob["FXUSDCAD"]["v"])
        for ob in raw.get("observations", [])
        if ob.get("FXUSDCAD", {}).get("v")
    }


def main() -> None:
    # a fresh pod has no log files; Frappe opens them before anything else
    for d in ("/home/frappe/logs", "/home/frappe/frappe-bench/asset.glia.org/logs"):
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "database.log"), "a").close()
    frappe.init(site="asset.glia.org", sites_path="/home/frappe/frappe-bench/sites")
    frappe.connect()
    frappe.set_user("Administrator")
    today = datetime.date.today()
    start = today - datetime.timedelta(days=10)
    rates = boc_rates(str(start), str(today))
    if not rates:
        raise SystemExit("no Bank of Canada observations returned")
    days = sorted(rates)
    created = 0
    for offset in range(0, 8):
        day = str(today - datetime.timedelta(days=offset))
        prior = [d for d in days if d <= day]
        if not prior:
            continue
        usd_per_cad = rates[prior[-1]]
        for frm, to, rate in (("USD", "CAD", usd_per_cad), ("CAD", "USD", 1 / usd_per_cad)):
            if frappe.db.exists(
                "Currency Exchange", {"date": day, "from_currency": frm, "to_currency": to}
            ):
                continue
            doc = frappe.new_doc("Currency Exchange")
            doc.date = day
            doc.from_currency = frm
            doc.to_currency = to
            doc.exchange_rate = round(rate, 6)
            doc.for_buying = 1
            doc.for_selling = 1
            doc.flags.ignore_permissions = True
            doc.insert(ignore_permissions=True)
            created += 1
    frappe.db.commit()
    print(f"currency rates: source=Bank of Canada USD/CAD date={days[-1]} created={created}")
    frappe.destroy()


if __name__ == "__main__":
    main()
