FROM jasonrivers/nagios:latest

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
    nagios-plugins-basic \
    nagios-plugins-standard \
    nagios-nrpe-plugin \
 && rm -rf /var/lib/apt/lists/*
