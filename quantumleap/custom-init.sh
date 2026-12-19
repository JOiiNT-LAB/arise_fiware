#!/bin/sh
# QuantumLeap entry point: inject.sh (subscriptions) in the background, then the API.
/src/ngsi-timeseries-api/src/inject.sh &
exec python /src/ngsi-timeseries-api/src/app.py
