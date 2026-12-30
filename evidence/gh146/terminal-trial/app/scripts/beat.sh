exec perl -MTime::HiRes=time,sleep -e '$|=1; while(1){open(F,">>",$ENV{BEAT}); printf F "%d\n", time*1000; close F; printf "T%d\n", time*1000; sleep 0.5}'
