#!/usr/bin/env python3
"""
Parse CloudTrail RunInstances events from stdin (aws cloudtrail lookup-events JSON).
Prints instance ID, state, public IP (or NONE), private IP, and subnet for each instance.
"""
import json
import sys

data = json.load(sys.stdin)
for e in data:
    ev = json.loads(e["event"])
    items = (ev.get("responseElements") or {}).get("instancesSet", {}).get("items", [])
    for i in items:
        eni = i.get("networkInterfaceSet", {}).get("items", [{}])[0]
        public_ip = eni.get("association", {}).get("publicIp", "NONE — no public IP")
        print(json.dumps({
            "time": e["time"],
            "instanceId": i.get("instanceId"),
            "state": i.get("instanceState", {}).get("name"),
            "publicIp": public_ip,
            "privateIp": eni.get("privateIpAddress"),
            "subnetId": eni.get("subnetId"),
        }, indent=2))
