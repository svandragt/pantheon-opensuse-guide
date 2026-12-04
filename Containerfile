FROM registry.opensuse.org/opensuse/tumbleweed
RUN zypper -n in osc build obs-service-download_files obs-service-source_validator obs-service-format_spec_file && zypper clean -a
WORKDIR /work
