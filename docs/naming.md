# Product names (PC1 / PC2 / EMP)

| Name | Meaning |
|------|---------|
| **PC1** | Live Perfect Consign — `curser-pos-specs`, `curser-pos-web`, `curser-pos-admin`. Production tenants. |
| **PC2** | This repository — `C:\laragon\www\perfect-consign`. Greenfield books + mall. Host port **5436**. |
| **EMP** | Archived Nest/Next mall prototype at `C:\laragon\www\emp`. Not the cutover target. |

Database roles, session settings and environment variables start with `pc2_`, `pc2.` and `PC2_`. Database functions and views have no prefix; each store's schema keeps them apart. Say **PC2** in plans and chat.

Cursor agents: see `.cursor/rules/pc1-pc2-naming.mdc`.

EMP ideas worth keeping in PC2: [emp-to-pc2.md](emp-to-pc2.md).  
Competitor forensics (copied out of EMP): [competitors/README.md](competitors/README.md).
