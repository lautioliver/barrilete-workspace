#!/bin/sh
# Corre lo que le pasan y termina siempre con 0; el estado de ese comando queda en la última línea ("rc=N").
# Para tests (tap.sh) de un comando que se espera que falle con 1 (como un `bk fix` que se niega): tap.sh no deja
# observar un 1 sin confundirlo con un crash, así que el caso mira "rc=1" y, aparte, lo que el comando dijo.
"$@"
rc=$?
echo "rc=$rc"
exit 0
