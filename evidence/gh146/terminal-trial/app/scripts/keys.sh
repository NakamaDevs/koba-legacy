stty raw -echo
exec perl -e '$|=1; while(read(STDIN,$c,1)){printf "<%02x>", ord $c}'
