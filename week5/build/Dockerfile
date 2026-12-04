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

RUN MPI_INC="$(mpicc --showme:compile)" && \
    MPI_LIB="$(mpicc --showme:link)" && \
    BLAS_INC="$(pkg-config --cflags openblas 2>/dev/null || find /usr/include -maxdepth 2 -name 'cblas.h' -exec dirname {} \; | head -n1 | sed 's|^|-I|')" && \
    BLAS_LIB="$(pkg-config --libs openblas 2>/dev/null || echo '-L/usr/lib64 -lopenblas')" && \
    echo "MPI_INC=$MPI_INC" && \
    echo "MPI_LIB=$MPI_LIB" && \
    echo "BLAS_INC=$BLAS_INC" && \
    echo "BLAS_LIB=$BLAS_LIB" && \
    cat << MAKEINC > Make.Linux_OpenBLAS
SHELL        = /bin/sh
CD           = cd
CP           = cp
LN_S         = ln -s
MKDIR        = mkdir -p
RM           = /bin/rm -f
TOUCH        = touch
ARCH         = Linux_OpenBLAS
TOPdir       = /usr/src/hpl
INCdir       = \$(TOPdir)/include
BINdir       = /opt/hpl/bin/\$(ARCH)
LIBdir       = \$(TOPdir)/lib/\$(ARCH)
HPL_OPTS     =
HPL_DEFS     = \$(HPL_OPTS)
MPinc        = ${MPI_INC}
MPlib        = ${MPI_LIB}
LAinc        = ${BLAS_INC}
LAlib        = ${BLAS_LIB}
F2CDEFS      = -DAdd_ -DF77_INTEGER=int -DStringSunStyle
HPL_INCLUDES = -I\$(INCdir) -I\$(INCdir)/\$(ARCH) \$(LAinc) \$(MPinc)
HPL_LIBS     = \$(LAlib) \$(MPlib) -lm
HPL_COMPILE  = \$(CC) \$(HPL_DEFS) \$(HPL_INCLUDES) \$(CCFLAGS)
HPL_LINK     = \$(CC) \$(CCFLAGS) \$(HPL_INCLUDES)
CC           = mpicc
CCFLAGS      = -O3 -fomit-frame-pointer
LINKER       = mpif90
LINKFLAGS    = \$(CCFLAGS)
ARCHIVER     = ar
ARFLAGS      = r
RANLIB       = ranlib
MAKEINC

RUN make startup arch=Linux_OpenBLAS && \
    (make arch=Linux_OpenBLAS > /tmp/hpl_make.log 2>&1 || { tail -n 60 /tmp/hpl_make.log; exit 1; }) && \
    ls -lh /opt/hpl/bin/Linux_OpenBLAS/xhpl

FROM rockylinux:9 AS runtime

ENV PATH="/usr/lib64/openmpi/bin:${PATH}" \
    LD_LIBRARY_PATH="/usr/lib64/openmpi/lib:${LD_LIBRARY_PATH:-}"

RUN dnf -y install --allowerasing openmpi openblas procps-ng && \
    dnf clean all && \
    mkdir -p /opt/hpl/bin/Linux_OpenBLAS

COPY --from=builder /opt/hpl/bin/Linux_OpenBLAS/xhpl /opt/hpl/bin/Linux_OpenBLAS/xhpl
COPY week5/build/HPL.dat /opt/hpl/bin/Linux_OpenBLAS/HPL.dat
COPY week5/build/run_hpl.sh /usr/local/bin/run-hpl

RUN sed -i 's/^4096/1024/' /opt/hpl/bin/Linux_OpenBLAS/HPL.dat && \
    sed -i 's/^128/64/' /opt/hpl/bin/Linux_OpenBLAS/HPL.dat && \
    mpirun --allow-run-as-root --oversubscribe -np 4 /opt/hpl/bin/Linux_OpenBLAS/xhpl | tee /tmp/smoke.out && \
    grep -q "PASSED" /tmp/smoke.out && \
    rm -f /tmp/smoke.out /opt/hpl/bin/Linux_OpenBLAS/HPL.out

COPY week5/build/HPL.dat /opt/hpl/bin/Linux_OpenBLAS/HPL.dat

WORKDIR /opt/hpl/bin/Linux_OpenBLAS
ENTRYPOINT ["/usr/local/bin/run-hpl"]
