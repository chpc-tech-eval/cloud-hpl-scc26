# syntax=docker/dockerfile:1
#
# HPL runner image — Week 5 (Reproducible Kubernetes HPL)
#
# What changed vs. the failing versions:
#  * runtime installs openblas-serial (the package that actually ships
#    libopenblas.so.0 on EL9) and fails the build loudly if xhpl has any
#    unresolved shared library (ldd check) instead of failing later in mpirun;
#  * the smoke test moved OUT of `docker build` into the CI workflow
#    (docker run), where its output is readable;
#  * HPL.dat is generated at run time from env vars, so ONE image digest
#    serves every run in the parameter study;
#  * HPL tarball is checksum-verified; build package versions are recorded
#    in /opt/hpl/BUILD-INFO; base image is pinned by digest from CI;
#  * no `dnf update`, no -march=native, runs as non-root (uid 1000).
#
# Build locally (WSL2, from repo root):
#   docker build -f week5/build/Dockerfile -t hpl-runner:dev --progress=plain .
#   docker run --rm --shm-size=1g -e SMOKE=1 hpl-runner:dev

ARG BASE_IMAGE=rockylinux:9

# ---------------------------------------------------------------- builder ---
FROM ${BASE_IMAGE} AS builder

ARG HPL_VERSION=2.3
# Published checksum of hpl-2.3.tar.gz (matches Spack and EasyBuild recipes).
ARG HPL_SHA256=32c5c17d22330e6f2337b681aded51637fb6008d3f0eb7c277b163fadd612830

ENV PATH="/usr/lib64/openmpi/bin:${PATH}"

# openblas-devel lives in CRB on Rocky 9; --enablerepo needs no extra plugin.
RUN dnf -y --enablerepo=crb --setopt=install_weak_deps=False install \
        gcc make findutils tar gzip \
        openmpi openmpi-devel openblas-devel \
 && dnf clean all

RUN curl -fsSL "https://www.netlib.org/benchmark/hpl/hpl-${HPL_VERSION}.tar.gz" -o /tmp/hpl.tar.gz \
 && echo "${HPL_SHA256}  /tmp/hpl.tar.gz" | sha256sum -c - \
 && mkdir -p /usr/src/hpl \
 && tar -xzf /tmp/hpl.tar.gz -C /usr/src/hpl --strip-components=1 \
 && rm -f /tmp/hpl.tar.gz

WORKDIR /usr/src/hpl

# Same Make.<arch> recipe that compiled successfully in CI run #8:
# start from HPL's own CBLAS template, override only paths/compilers.
# NOTE: plain serial `make` on purpose — HPL 2.3's makefiles are not
# parallel-safe without an extra patch.
RUN CBLAS_DIR="$(dirname "$(find /usr/include -name 'cblas.h' | head -n1)")" \
 && BLAS_LIB_DIR="$(dirname "$(find /usr/lib64 -name 'libopenblas.so' | head -n1)")" \
 && MPI_INC="$(mpicc --showme:compile)" \
 && MPI_LIB="$(mpicc --showme:link)" \
 && echo "CBLAS_DIR=${CBLAS_DIR} BLAS_LIB_DIR=${BLAS_LIB_DIR}" \
 && test -f "${CBLAS_DIR}/cblas.h" && test -e "${BLAS_LIB_DIR}/libopenblas.so" \
 && cp setup/Make.Linux_PII_CBLAS Make.Linux_OpenBLAS \
 && sed -i \
      -e "s|^ARCH[[:space:]]*=.*|ARCH         = Linux_OpenBLAS|" \
      -e "s|^TOPdir[[:space:]]*=.*|TOPdir       = /usr/src/hpl|" \
      -e "s|^BINdir[[:space:]]*=.*|BINdir       = /opt/hpl/bin/\$(ARCH)|" \
      -e "s|^LIBdir[[:space:]]*=.*|LIBdir       = /usr/src/hpl/lib/\$(ARCH)|" \
      -e "s|^MPinc[[:space:]]*=.*|MPinc        = ${MPI_INC}|" \
      -e "s|^MPlib[[:space:]]*=.*|MPlib        = ${MPI_LIB}|" \
      -e "s|^LAinc[[:space:]]*=.*|LAinc        = -I${CBLAS_DIR}|" \
      -e "s|^LAlib[[:space:]]*=.*|LAlib        = -L${BLAS_LIB_DIR} -lopenblas|" \
      -e "s|^CC[[:space:]]*=.*|CC           = mpicc|" \
      -e "s|^CCFLAGS[[:space:]]*=.*|CCFLAGS      = \$(HPL_DEFS) -fomit-frame-pointer -O3 -w|" \
      -e "s|^LINKER[[:space:]]*=.*|LINKER       = mpicc|" \
      -e "s|^LINKFLAGS[[:space:]]*=.*|LINKFLAGS    = \$(CCFLAGS)|" \
      Make.Linux_OpenBLAS \
 && mkdir -p /usr/src/hpl/lib/Linux_OpenBLAS /opt/hpl/bin/Linux_OpenBLAS \
 && make startup arch=Linux_OpenBLAS \
 && make arch=Linux_OpenBLAS \
 && test -x /opt/hpl/bin/Linux_OpenBLAS/xhpl

# Record the exact build inputs (goes into the image for provenance).
RUN { echo "hpl_version=${HPL_VERSION}"; \
      echo "hpl_tarball_sha256=${HPL_SHA256}"; \
      echo "build_cc=$(gcc --version | head -n1)"; \
      echo "build_mpicc=$(mpicc --showme:version 2>&1 | head -n1)"; \
      rpm -q --qf 'build_pkg=%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' \
          openmpi openmpi-devel openblas-devel openblas-serial gcc || true; \
    } > /opt/hpl/BUILD-INFO \
 && cp Make.Linux_OpenBLAS /opt/hpl/Make.Linux_OpenBLAS \
 && cat /opt/hpl/BUILD-INFO

# ---------------------------------------------------------------- runtime ---
FROM ${BASE_IMAGE} AS runtime

ARG HPL_VERSION=2.3
ARG GIT_COMMIT=unknown

# openblas-serial  -> libopenblas.so.0 (single-threaded; one rank per core)
# openssh-clients  -> Open MPI's launcher (also needed for single-node runs)
# openssh-server   -> two-node runs: MPI Operator workers run an unprivileged
#                     sshd so the launcher can start ranks on them
# util-linux       -> lscpu, recorded in every run manifest
RUN dnf -y --enablerepo=crb --setopt=install_weak_deps=False install \
        openmpi openblas-serial openssh-clients openssh-server util-linux \
 && dnf clean all \
 && useradd -u 1000 -m hpl \
 && mkdir -p /work && chown 1000:1000 /work

# --- two-node (MPI Operator) ssh setup, non-root, same pattern as the
#     operator's own base image: sshd runs as uid 1000 on port 2222, using the
#     per-job key the operator mounts at /home/hpl/.ssh (sshAuthMountPath).
#     No keys are baked into the image.
RUN printf '%s\n' \
      'Port 2222' \
      'PidFile /home/hpl/sshd.pid' \
      'HostKey /home/hpl/.ssh/id_rsa' \
      'AuthorizedKeysFile .ssh/authorized_keys' \
      'StrictModes no' \
      'PasswordAuthentication no' \
      'KbdInteractiveAuthentication no' \
      'PermitRootLogin no' \
      'UsePAM no' \
      > /home/hpl/.sshd_config \
 && printf '%s\n' \
      'Host *' \
      '    Port 2222' \
      '    StrictHostKeyChecking no' \
      '    UserKnownHostsFile /dev/null' \
      '    LogLevel ERROR' \
      > /etc/ssh/ssh_config.d/05-mpi.conf \
 && chown 1000:1000 /home/hpl/.sshd_config

ENV PATH="/usr/lib64/openmpi/bin:${PATH}" \
    LD_LIBRARY_PATH="/usr/lib64/openmpi/lib" \
    OMPI_MCA_btl_vader_single_copy_mechanism=none \
    OPENBLAS_NUM_THREADS=1 \
    OMP_NUM_THREADS=1 \
    HPL_VERSION=${HPL_VERSION} \
    HPL_IMAGE_GIT_COMMIT=${GIT_COMMIT}

COPY --from=builder /opt/hpl/bin/Linux_OpenBLAS/xhpl /opt/hpl/bin/xhpl
COPY --from=builder /opt/hpl/BUILD-INFO /opt/hpl/Make.Linux_OpenBLAS /opt/hpl/
COPY week5/build/run_hpl.sh /usr/local/bin/run-hpl

# Fail the BUILD (with a readable message) if any shared library is missing.
RUN chmod 0755 /usr/local/bin/run-hpl \
 && ldd /opt/hpl/bin/xhpl \
 && if ldd /opt/hpl/bin/xhpl | grep -q 'not found'; then \
        echo 'ERROR: xhpl has unresolved shared libraries (see ldd above)' >&2; exit 1; \
    fi \
 && rpm -q --qf 'runtime_pkg=%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' \
        openmpi openblas-serial >> /opt/hpl/BUILD-INFO \
 && echo "image_git_commit=${GIT_COMMIT}" >> /opt/hpl/BUILD-INFO

LABEL org.opencontainers.image.title="hpl-runner" \
      org.opencontainers.image.description="HPL ${HPL_VERSION} + Open MPI + OpenBLAS (EL9), SCC26 Week 5" \
      org.opencontainers.image.revision="${GIT_COMMIT}"

USER 1000
WORKDIR /work
ENTRYPOINT ["/usr/local/bin/run-hpl"]
