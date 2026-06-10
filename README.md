# nagiosGrafana — Local Network Monitoring Stack

A self-contained Docker stack that monitors multiple hosts on a local network using **Nagios** (alerting), **Prometheus** (metrics collection), and **Grafana** (dashboards).

| Service    | Port  | URL                              | Default credentials         |
|------------|-------|----------------------------------|-----------------------------|
| Grafana    | 8069  | http://localhost:8069            | admin / admin               |
| Nagios     | 8068  | http://localhost:8068/nagios     | nagiosadmin / nagios        |
| Prometheus | 9090  | http://localhost:9090            | _(none)_                    |

> **The machine running the stack is always monitored automatically** as `localhost`.

---

## Quick Start

### 1. Prerequisites (this machine)

- Docker + Docker Compose v2
- Python 3 + pyyaml (`pip3 install pyyaml`)

### 2. Define your hosts

Edit `hosts.yml`:

```yaml
hosts:
  - name: ubuntu-server-1
    address: 192.168.1.10
    type: ubuntu
    description: "Ubuntu Server 1"

  - name: windows-workstation-1
    address: 192.168.1.20
    type: windows
    description: "Windows Workstation 1"
```

Fields:
| Field | Required | Values |
|-------|----------|--------|
| `name` | yes | Unique identifier, no spaces |
| `address` | yes | IP or hostname reachable from this machine |
| `type` | yes | `ubuntu` or `windows` |
| `description` | no | Human-friendly label |

### 3. Start the stack

```bash
./init.sh
```

This generates `prometheus/prometheus.yml` and `nagios/etc/objects/hosts/*.cfg` from `hosts.yml`, then starts all containers.

### 4. Apply changes after editing hosts

```bash
./init.sh --reload
```

---

## What You Need on Target Computers

### Ubuntu / Linux targets

Install two agents: **node_exporter** (Prometheus metrics) and **NRPE** (Nagios remote checks).

#### node_exporter — Prometheus metrics (port 9100)

```bash
# Resolve the latest version tag and download (current latest: v1.11.1)
VERSION=$(curl -s https://api.github.com/repos/prometheus/node_exporter/releases/latest \
  | grep '"tag_name"' | cut -d'"' -f4 | tr -d 'v')
wget "https://github.com/prometheus/node_exporter/releases/download/v${VERSION}/node_exporter-${VERSION}.linux-amd64.tar.gz"
tar xvf "node_exporter-${VERSION}.linux-amd64.tar.gz"
sudo cp "node_exporter-${VERSION}.linux-amd64/node_exporter" /usr/local/bin/
sudo useradd -rs /bin/false node_exporter

# Create systemd service
sudo tee /etc/systemd/system/node_exporter.service <<EOF
[Unit]
Description=Prometheus Node Exporter
After=network.target

[Service]
User=node_exporter
ExecStart=/usr/local/bin/node_exporter
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now node_exporter
```

Open firewall port:
```bash
sudo ufw allow 9100/tcp
```

#### NRPE — Nagios remote checks (port 5666)

```bash
sudo apt-get install -y nagios-nrpe-server nagios-plugins-basic nagios-plugins-standard nagios-plugins-contrib
```

A complete, ready-to-use nrpe.cfg is provided in [target-configs/nrpe.cfg](target-configs/nrpe.cfg).
**Do not patch the default nrpe.cfg piecemeal** — copy and edit this file instead:

```bash
# 1. Find the real path of check_mem.pl on this machine
find /usr/lib/nagios /usr/share/nagios-plugins -name "check_mem*" 2>/dev/null

# 2. Copy the provided config (replace the default one entirely)
# Transfer from the machine running Docker (replace IPs as needed):
scp ~/nagiosGrafana/target-configs/nrpe.cfg user@<TARGET_IP>:/tmp/nrpe.cfg
# Then on the target machine:
sudo cp /tmp/nrpe.cfg /etc/nagios/nrpe.cfg

# 3. Set the Stack host IP and comment out include_dir:
sudo sed -i 's/allowed_hosts=.*/allowed_hosts=127.0.0.1,<STACK_HOST_IP>/' /etc/nagios/nrpe.cfg
sudo sed -i 's|^include_dir=.*|#&|' /etc/nagios/nrpe.cfg

# 4. Find the memory plugin name — it differs by Ubuntu version:
#   Ubuntu 20.04: check_mem.pl   Ubuntu 22.04+: check_memory
find /usr/lib/nagios /usr/share/nagios-plugins -name "check_mem*" -o -name "check_memory" 2>/dev/null
# Update the check_mem line to match (example for 22.04+):
sudo sed -i 's|command\[check_mem\]=.*|command[check_mem]=/usr/lib/nagios/plugins/check_memory -w 20% -c 10%|' \
  /etc/nagios/nrpe.cfg

# 5. Verify all six commands are active (none commented out):
grep "^command\[" /etc/nagios/nrpe.cfg

# 6. Test each plugin binary directly before starting NRPE:
/usr/lib/nagios/plugins/check_load   -w 15,10,5 -c 30,25,20
/usr/lib/nagios/plugins/check_disk   -w 20% -c 10% -p /
/usr/lib/nagios/plugins/check_memory -w 20% -c 10%   # or check_mem.pl on 20.04
/usr/lib/nagios/plugins/check_procs  -w 250 -c 400
/usr/lib/nagios/plugins/check_users  -w 5 -c 10
/usr/lib/nagios/plugins/check_swap   -w 20% -c 10%

# 6. Start NRPE and open the firewall
sudo systemctl enable --now nagios-nrpe-server
sudo ufw allow 5666/tcp

# 7. Verify NRPE responds locally for every command:
for cmd in check_load check_disk check_mem check_procs check_users check_swap; do
    echo -n "$cmd: "
    /usr/lib/nagios/plugins/check_nrpe -H 127.0.0.1 -n -c $cmd
done
```

> **"Receive header underflow" on any command** means that command is either missing from
> nrpe.cfg or its plugin binary is not found / crashes. Step 7 above isolates exactly
> which command is broken before Nagios ever tries it remotely.

| Command | Threshold meaning |
|---------|-------------------|
| `check_load` | warn: 15,10,5 (1/5/15m) crit: 30,25,20 |
| `check_disk` | warn: <20% free, crit: <10% free |
| `check_mem` | warn: >80% used, crit: >90% used |
| `check_procs` | warn: >400 procs, crit: >600 |
| `check_users` | warn: >5 users, crit: >10 |
| `check_swap` | warn: <20% free, crit: <10% free |

---

### Windows targets

Install two agents: **windows_exporter** (Prometheus metrics) and **NSClient++** (Nagios NRPE checks).

#### windows_exporter — Prometheus metrics (port 9182)

1. Download the latest MSI from:  
   https://github.com/prometheus-community/windows_exporter/releases

2. Install with the collectors you need (recommended):
   ```powershell
   msiexec /i windows_exporter-*.msi ENABLED_COLLECTORS="cpu,memory,logical_disk,net,os,system,cs"
   ```

3. Allow the port through Windows Firewall:
   ```powershell
   New-NetFirewallRule -DisplayName "windows_exporter" -Direction Inbound -Protocol TCP -LocalPort 9182 -Action Allow
   ```

4. The service starts automatically. Verify at `http://<host-ip>:9182/metrics`.

#### NSClient++ — Nagios NRPE checks (port 5666)

1. Download NSClient++ from https://nsclient.org/download/

2. During install, check:
   - **NRPE Server** module
   - **Check Plugins** module
   - Set **Allowed hosts** to the IP of the machine running this stack

3. Or configure manually in `C:\Program Files\NSClient++\nsclient.ini`:
   ```ini
   [/settings/default]
   allowed hosts = 127.0.0.1, <STACK_HOST_IP>

   [/settings/NRPE/server]
   port = 5666
   ; SSL must be disabled — NSClient++ and Linux OpenSSL use incompatible cipher suites.
   ; The Nagios container uses check_nrpe -n (no SSL) for Windows targets.
   use ssl = false
   insecure = true

   [/modules]
   NRPEServer = enabled
   CheckSystem = enabled
   CheckDisk = enabled
   ```

4. Allow firewall:
   ```powershell
   New-NetFirewallRule -DisplayName "NSClient++ NRPE" -Direction Inbound -Protocol TCP -LocalPort 5666 -Action Allow
   ```

5. Restart NSClient++ service.

NSClient++ NRPE commands expected by Nagios:

| Command | What it checks |
|---------|---------------|
| `check_cpu` | CPU load (%) |
| `check_memory` | Physical memory usage |
| `check_drivesize` | Drive C: usage |
| `check_uptime` | System uptime |
| `check_services` | Critical Windows services |

---

## Grafana Dashboards

Two pre-provisioned dashboards are available in the **Hosts** folder:

| Dashboard | Panels |
|-----------|--------|
| **Linux Host Overview** | Uptime, CPU%, Memory%, Disk%, CPU time series (stacked by mode), Load average (1/5/15m), Memory detail, Disk I/O, Disk space per filesystem, Network traffic, Network errors, File descriptors, Context switches |
| **Windows Host Overview** | Uptime, CPU%, Memory%, C: Disk%, CPU time series (stacked), Memory detail, Disk space per volume, Disk I/O, Network traffic, Processes, System calls |

Use the **Host** dropdown at the top of each dashboard to switch between monitored hosts.

---

## Nagios Checks

Nagios checks are grouped by host. Each host gets:

**All hosts:**
- Host alive (ICMP ping)

**Ubuntu hosts (via NRPE):**
- SSH availability
- CPU Load
- Memory Usage
- Disk Usage (/)
- Swap Usage
- Running Processes
- Logged-in Users

**Windows hosts (via NRPE / NSClient++):**
- CPU Load
- Memory Usage
- C: Disk Usage
- Uptime
- Windows Services

Hosts are grouped into `all-hosts`, `ubuntu-hosts`, and `windows-hosts` in Nagios hostgroups.

---

## Customising Credentials

Edit `.env` before starting the stack:

```dotenv
GRAFANA_USER=admin
GRAFANA_PASSWORD=yourpassword
NAGIOS_USER=nagiosadmin
NAGIOS_PASSWORD=yourpassword
```

---

## Directory Structure

```
.
├── docker-compose.yml          # Stack definition
├── hosts.yml                   # Edit this to add/remove hosts
├── init.sh                     # Start or reload the stack
├── generate-configs.py         # Generates Prometheus + Nagios configs from hosts.yml
├── .env                        # Credentials
├── prometheus/
│   └── prometheus.yml          # Auto-generated — do not edit manually
├── nagios/
│   └── etc/
│       ├── nagios.cfg
│       ├── cgi.cfg
│       ├── resource.cfg
│       └── objects/
│           ├── commands.cfg
│           ├── contacts.cfg
│           ├── timeperiods.cfg
│           ├── templates.cfg
│           ├── localhost.cfg
│           ├── hostgroups.cfg  # Auto-generated
│           └── hosts/          # Auto-generated per-host configs
└── grafana/
    └── provisioning/
        ├── datasources/
        │   └── prometheus.yml
        └── dashboards/
            ├── dashboards.yml
            ├── linux-overview.json
            └── windows-overview.json
```
