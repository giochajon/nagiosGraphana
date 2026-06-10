#!/usr/bin/env python3
"""
Reads hosts.yml and generates:
  - prometheus/prometheus.yml   (scrape targets)
  - nagios/etc/objects/hosts/   (per-host Nagios configs)
  - nagios/etc/objects/hostgroups.cfg
"""
import sys
import os
from pathlib import Path

try:
    import yaml
except ImportError:
    print("ERROR: pyyaml is required. Install with: pip3 install pyyaml")
    sys.exit(1)

BASE = Path(__file__).parent


def load_hosts():
    path = BASE / "hosts.yml"
    with open(path) as f:
        data = yaml.safe_load(f)
    return data.get("hosts") or []


# ---------------------------------------------------------------------------
# Prometheus
# ---------------------------------------------------------------------------

def generate_prometheus(hosts):
    ubuntu_targets = []
    windows_targets = []

    for h in hosts:
        label = {"host": h["name"], "os": h["type"]}
        if h["type"] == "ubuntu":
            ubuntu_targets.append({"targets": [f"{h['address']}:9100"], "labels": label})
        elif h["type"] == "windows":
            windows_targets.append({"targets": [f"{h['address']}:9182"], "labels": label})

    scrape_configs = [
        {
            "job_name": "prometheus",
            "static_configs": [{"targets": ["localhost:9090"]}],
        },
        {
            "job_name": "localhost",
            "static_configs": [{"targets": ["node-exporter:9100"]}],
            "relabel_configs": [
                {"target_label": "host", "replacement": "localhost"},
                {"target_label": "os",   "replacement": "ubuntu"},
            ],
        },
    ]

    if ubuntu_targets:
        scrape_configs.append({
            "job_name": "ubuntu-hosts",
            "static_configs": ubuntu_targets,
        })

    if windows_targets:
        scrape_configs.append({
            "job_name": "windows-hosts",
            "static_configs": windows_targets,
        })

    config = {
        "global": {
            "scrape_interval": "15s",
            "evaluation_interval": "15s",
        },
        "scrape_configs": scrape_configs,
    }

    out = BASE / "prometheus" / "prometheus.yml"
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w") as f:
        yaml.dump(config, f, default_flow_style=False, sort_keys=False)
    print(f"  [prometheus] {out}")


# ---------------------------------------------------------------------------
# Nagios helpers
# ---------------------------------------------------------------------------

def _service(host_name, service_description, check_command, interval=5):
    return f"""define service {{
    use                     generic-service
    host_name               {host_name}
    service_description     {service_description}
    check_command           {check_command}
    check_interval          {interval}
    retry_interval          1
    max_check_attempts      3
    check_period            24x7
    notification_interval   30
    notification_period     24x7
}}
"""


def ubuntu_services(name):
    checks = [
        ("SSH",              "check_ssh"),
        ("CPU Load",         "check_nrpe!check_load"),
        ("Memory Usage",     "check_nrpe!check_mem"),
        ("Disk Usage",       "check_nrpe!check_disk"),
        ("Swap Usage",       "check_nrpe!check_swap"),
        ("Running Procs",    "check_nrpe!check_procs"),
        ("Logged-in Users",  "check_nrpe!check_users"),
    ]
    return "\n".join(_service(name, desc, cmd) for desc, cmd in checks)


def windows_services(name):
    # check_nrpe_win uses -n (no SSL) because NSClient++ SSL is incompatible
    # with Linux OpenSSL ADH ciphers. Set "use ssl = false" in nsclient.ini.
    checks = [
        ("CPU Load",        "check_nrpe_win!check_cpu"),
        ("Memory Usage",    "check_nrpe_win!check_memory"),
        ("C: Disk Usage",   "check_nrpe_win!check_drivesize"),
        ("Uptime",          "check_nrpe_win!check_uptime"),
        ("Services",        "check_nrpe_win!check_service"),
    ]
    return "\n".join(_service(name, desc, cmd) for desc, cmd in checks)


def generate_nagios_host(host):
    name   = host["name"]
    addr   = host["address"]
    htype  = host["type"]
    desc   = host.get("description", name)
    tmpl   = "linux-server" if htype == "ubuntu" else "windows-server"

    cfg  = f"# Auto-generated config for {name}\n"
    cfg += f"""define host {{
    use                     {tmpl}
    host_name               {name}
    alias                   {desc}
    address                 {addr}
    check_command           check-host-alive
    max_check_attempts      3
    check_period            24x7
    notification_interval   30
    notification_period     24x7
}}
"""
    if htype == "ubuntu":
        cfg += "\n" + ubuntu_services(name)
    elif htype == "windows":
        cfg += "\n" + windows_services(name)

    out_dir = BASE / "nagios" / "etc" / "objects" / "hosts"
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{name}.cfg"
    with open(out, "w") as f:
        f.write(cfg)
    print(f"  [nagios]     {out}")


def generate_hostgroups(hosts):
    ubuntu_names  = [h["name"] for h in hosts if h["type"] == "ubuntu"]
    windows_names = [h["name"] for h in hosts if h["type"] == "windows"]
    all_names     = ["localhost"] + [h["name"] for h in hosts]

    cfg = "# Auto-generated hostgroups\n\n"

    cfg += f"""define hostgroup {{
    hostgroup_name  all-hosts
    alias           All Monitored Hosts
    members         {",".join(all_names)}
}}
"""

    if ubuntu_names:
        cfg += f"""
define hostgroup {{
    hostgroup_name  ubuntu-hosts
    alias           Ubuntu / Linux Hosts
    members         localhost,{",".join(ubuntu_names)}
}}
"""

    if windows_names:
        cfg += f"""
define hostgroup {{
    hostgroup_name  windows-hosts
    alias           Windows Hosts
    members         {",".join(windows_names)}
}}
"""

    out = BASE / "nagios" / "etc" / "objects" / "hostgroups.cfg"
    with open(out, "w") as f:
        f.write(cfg)
    print(f"  [nagios]     {out}")


# ---------------------------------------------------------------------------

def main():
    hosts = load_hosts()
    print(f"Loaded {len(hosts)} remote host(s) from hosts.yml\n")
    print("Generating configs...")
    generate_prometheus(hosts)
    for h in hosts:
        generate_nagios_host(h)
    generate_hostgroups(hosts)
    print(f"\nDone. Hosts configured:")
    print("  localhost (this machine) — always included")
    for h in hosts:
        print(f"  {h['name']} ({h['address']}) [{h['type']}]")


if __name__ == "__main__":
    main()
