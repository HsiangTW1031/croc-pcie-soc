# Project tool image: the IIC-OSIC-TOOLS image plus what the UVM flow needs.
#   - z3: constraint solver that Verilator's randomize() calls at run time
#   - Accellera uvm-core, pinned (Apache-2.0), at /opt/uvm-core
# Built automatically by scripts/eda.sh when it is missing.
FROM hpretl/iic-osic-tools:2026.09@sha256:b87b3f1af9ba72d9486466ea777cf4248e96e20d9dba76d67259bc185db3859c
USER root
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends z3 \
 && rm -rf /var/lib/apt/lists/*
ARG UVM_CORE_REV=78c06547a2a0a29b3dc9dcafae62b75b2ff61544
ADD https://github.com/accellera-official/uvm-core/archive/${UVM_CORE_REV}.tar.gz /tmp/uvm-core.tar.gz
RUN mkdir -p /opt/uvm-core \
 && tar -xzf /tmp/uvm-core.tar.gz -C /opt/uvm-core --strip-components=1 \
 && rm /tmp/uvm-core.tar.gz
ENV UVM_HOME=/opt/uvm-core/src
