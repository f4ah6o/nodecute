"""予算超過時にプロジェクトの課金を外し、VM などの課金リソースを止める。

Why not: VM だけ stop する案は却下。ディスクや他サービスの課金が残り、
予算の上限を保証できない。課金リンク解除なら確実に全課金が止まる。
"""
import base64
import json
import os

import functions_framework
from googleapiclient import discovery

PROJECT_ID = os.environ["TARGET_PROJECT_ID"]


@functions_framework.cloud_event
def stop_billing(cloud_event):
    data = json.loads(base64.b64decode(cloud_event.data["message"]["data"]))
    cost = data["costAmount"]
    budget = data["budgetAmount"]
    if cost < budget:
        print(f"cost {cost} < budget {budget}: no action")
        return

    billing = discovery.build("cloudbilling", "v1", cache_discovery=False)
    name = f"projects/{PROJECT_ID}"
    info = billing.projects().getBillingInfo(name=name).execute()
    if not info.get("billingEnabled"):
        print("billing already disabled")
        return
    billing.projects().updateBillingInfo(
        name=name, body={"billingAccountName": ""}
    ).execute()
    print(f"billing disabled for {PROJECT_ID}: cost {cost} >= budget {budget}")
