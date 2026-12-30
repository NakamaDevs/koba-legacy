exec perl -MTime::HiRes=time,sleep -e '$|=1; while(1){printf "T%d\n", time*1000; sleep 0.5}'
