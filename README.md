# Terracloud

## Dev session workflow

The dev compute (App Service Plan and Web App) is ephemeral to control costs.
It must exist only during a working session.

1. **Start a session:** run the `Terraform Dev - Apply` workflow from `main`
   (Actions → Terraform Dev - Apply → Run workflow).
2. **End a session:** run the `Terraform Dev - Destroy` workflow from `main`
   and type `destroy-dev` to confirm.

Only the App Service Plan and the Web App are destroyed.
ACR, managed identity and role assignments are durable and remain in place.

> Merging to `main` no longer applies infrastructure changes automatically.
> Run the apply workflow after merging an infrastructure change.