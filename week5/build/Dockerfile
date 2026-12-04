FROM rockylinux:9 AS builder

ARG HPL_VERSION=2.3
ENV PATH="/usr/lib64/openmpi/bin:${PATH}" \
    LD_LIBRARY_PATH="/usr/lib64/openmpi/lib:${LD_LIBRARY_PATH:-}"

RUN dnf -y update && \
    dnf -y install dnf-plugins-core epel-release && \
    dnf config-manager --set-enabled crb && \
    dnf -y install --allowerasing \
      gcc gcc-gfortran make pkgconf-pkg-config tar gzip bzip2 which procps-ng \
      openmpi openmpi-devel openblas openblas-devel && \
    dnf clean all

RUN mkdir -p /usr/src/hpl /opt/hpl/bin/Linux_OpenBLAS && \
    curl -fsSL "https://www.netlib.org/benchmark/hpl/hpl-${HPL_VERSION}.tar.gz" -o /tmp/hpl.tar.gz && \
    tar -xzf /tmp/hpl.tar.gz -C /usr/src/hpl --strip-components=1 && \
    rm -f /tmp/hpl.tar.gz

WORKDIR /usr/src/hpl

RUN CBLAS_DIR="$(dirname "$(find /usr/include -name 'cblas.h' | head -n1)")" && \
    BLAS_LIB_DIR="$(dirname "$(find /usr/lib64 /usr/lib -name 'libopenblas.so*' | head -n1)")" && \
    MPI_INC="$(mpicc --showme:compile)" && \
    MPI_LIB="$(mpicc --showme:link)" && \
    echo "CBLAS_DIR=$CBLAS_DIR BLAS_LIB_DIR=$BLAS_LIB_DIR" && \
    cp setup/Make.Linux_PII_CBLAS Make.Linux_OpenBLAS && \
    sed -i "s|^ARCH[[:space:]]*=.*|ARCH         = Linux_OpenBLAS|" Make.Linux_OpenBLAS && \
    sed -i "s|^TOPdir[[:space:]]*=.*|TOPdir       = /usr/src/hpl|" Make.Linux_OpenBLAS && \
    sed -i "s|^BINdir[[:space:]]*=.*|BINdir       = /opt/hpl/bin/\$(ARCH)|" Make.Linux_OpenBLAS && \
    sed -i "s|^LIBdir[[:space:]]*=.*|LIBdir       = /usr/src/hpl/lib/\$(ARCH)|" Make.Linux_OpenBLAS && \
    sed -i "s|^MPinc[[:space:]]*=.*|MPinc        = ${MPI_INC}|" Make.Linux_OpenBLAS && \
    sed -i "s|^MPlib[[:space:]]*=.*|MPlib        = ${MPI_LIB}|" Make.Linux_OpenBLAS && \
    sed -i "s|^LAinc[[:space:]]*=.*|LAinc        = -I${CBLAS_DIR}|" Make.Linux_OpenBLAS && \
    sed -i "s|^LAlib[[:space:]]*=.*|LAlib        = -L${BLAS_LIB_DIR} -lopenblas|" Make.Linux_OpenBLAS && \
    sed -i "s|^CC[[:space:]]*=.*|CC           = mpicc|" Make.Linux_OpenBLAS && \
    sed -i "s|^CCFLAGS[[:space:]]*=.*|CCFLAGS      = \$(HPL_DEFS) -fomit-frame-pointer -O3 -w|" Make.Linux_OpenBLAS && \
    sed -i "s|^LINKER[[:space:]]*=.*|LINKER       = mpicc|" Make.Linux_OpenBLAS && \
    sed -i "s|^LINKFLAGS[[:space:]]*=.*|LINKFLAGS    = \$(CCFLAGS)|" Make.Linux_OpenBLAS && \
    mkdir -p /usr/src/hpl/lib/Linux_OpenBLAS && \
    make startup arch=Linux_OpenBLAS && \
    make arch=Linux_OpenBLAS && \
    ls -lh /opt/hpl/bin/Linux_OpenBLAS/xhpl

FROM rockylinux:9 AS runtime

ENV PATH="/usr/lib64/openmpi/bin:${PATH}" \
    LD_LIBRARY_PATH="/usr/lib64/openmpi/lib:${LD_LIBRARY_PATH:-}" \
    PMIX_MCA_gds="^ds12,hash" \
    OMPI_MCA_btl_vader_single_copy_mechanism="none" \
    OMPI_MCA_pmix="^s1,s2,cray,isolated"

RUN dnf -y install --allowerasing openmpi openblas procps-ng && \
    dnf clean all && \
    mkdir -p /opt/hpl/bin/Linux_OpenBLAS

COPY --from=builder /opt/hpl/bin/Linux_OpenBLAS/xhpl /opt/hpl/bin/Linux_OpenBLAS/xhpl
COPY week5/build/HPL.dat /opt/hpl/bin/Linux_OpenBLAS/HPL.dat
COPY week5/build/run_hpl.sh /usr/local/bin/run-hpl

WORKDIR /opt/hpl/bin/Linux_OpenBLAS

RUN /bin/bash -o pipefail -c " \
    sed -i 's/^4096/1024/' /opt/hpl/bin/Linux_OpenBLAS/HPL.dat && \
    sed -i 's/^128/64/' /opt/hpl/bin/Linux_OpenBLAS/HPL.dat && \
    mpirun --allow-run-as-root --oversubscribe -np 4 ./xhpl 2>&1 | tee /tmp/smoke.out && \
    cat /tmp/smoke.out && \
    ! grep -qi 'FAILED' /tmp/smoke.out && \
    grep -qi 'PASSED' /tmp/smoke.out && \
    rm -f /tmp/smoke.out /opt/hpl/bin/Linux_OpenBLAS/HPL.out"

COPY week5/build/HPL.dat /opt/hpl/bin/Linux_OpenBLAS/HPL.dat

ENTRYPOINT ["/usr/local/bin/run-hpl"]
