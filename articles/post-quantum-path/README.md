# Is the whole path through Azure post-quantum?

Article: <https://cloudtales.gr/azure-post-quantum-tls-hop-by-hop/>

Follows a request hop by hop and shows whether each TLS connection can use a hybrid post-quantum key exchange:
client → Front Door → origin, and App Service → Key Vault, Storage, SQL and Entra ID.

- `tls_groups.py`: asks a server which key exchange groups it accepts, or listens and shows what a client offers.
  Python only, no OpenSSL 3.5 needed.
- `main.bicep`: the lab resources.
- `client.cs` and `app/`: the same .NET 10 `HttpClient` call, from two container images and from App Service.
- `lab.sh`: deploys, measures, and cleans up.
- `verify.sh`: asks the same questions again with the real OpenSSL 3.5, from a container inside the region.

```bash
bash lab.sh
bash verify.sh
bash lab.sh net11
bash lab.sh cleanup
```

Check your own endpoints without deploying anything:

```bash
python3 tls_groups.py ask www.example.com myvault.vault.azure.net myserver.database.windows.net:1433
```
