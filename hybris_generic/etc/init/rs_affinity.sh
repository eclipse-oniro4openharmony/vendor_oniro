#!/bin/sh
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0

# rs_affinity.sh <cpu mask>: keep the render thread of render_service on the big cores.
#
# The thread is SCHED_FIFO. The MediaTek scheduler of the Plinius leaves such a thread on the little core
# it woke up on, whatever sched_util_clamp_min_rt_default says: about 20 ms a frame instead of 7.
mask=$1
pid=$(pidof render_service) || exit 1
for t in /proc/$pid/task/*; do
    if [ "$(cat $t/comm)" = "RSUniRenderThre" ]; then
        taskset -p $mask ${t##*/}
    fi
done
