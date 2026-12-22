# The default that opens RDP to the internet

Article: <https://cloudtales.gr/azure-default-opens-rdp-to-the-internet/>

- `deny-rdp-from-internet.json`: an Azure Policy rule that denies any NSG rule that lets the internet reach port 3389.
- `lab.sh`: shows which security type a default `az vm create` asks for, then tests the policy. It creates no VM.

```bash
bash lab.sh
bash lab.sh cleanup
```
