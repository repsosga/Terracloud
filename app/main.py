import os

from azure.monitor.opentelemetry import configure_azure_monitor
from azure.identity import ManagedIdentityCredential 

if os.getenv("APPLICATIONINSIGHTS_CONNECTION_STRING"):
    configure_azure_monitor(
        credential=ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"]),
    )

from fastapi import FastAPI # noqa: E402 - must be imported after configure_azure_monitor

app = FastAPI()

@app.get("/health")
def health_check():
    return {"status": "ok"}