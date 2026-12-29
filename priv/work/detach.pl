# Runs a program that goes on when Koba ends, and lets a new Koba find it again. The folder has all
# that is known about the program. See docs/specs/k48-durable-steps.md.
#
#   perl detach.pl run FOLDER RUN_PL SECONDS PROGRAM [ARGUMENTS]    starts it one time, and waits for its end
#   perl detach.pl wait FOLDER                                      only waits for its end
#   perl detach.pl seal FOLDER                                      a program that did not start never starts
#   perl detach.pl stop FOLDER                                      ends it with all its children
#
# The files: `lock` is locked while the program works, so a number of an old process cannot confuse this,
# also after a new start of the computer. `claim` has the process that keeps the program, `closed` forbids
# a start, `output` has the output, and `status` the exit status.
#
# Status 0: the program ended, and `status` is there. 3: it did not start, or it ended without a status,
# for example because the computer stopped. `run` and `wait` then print the end of the output.
use strict;
use warnings;
use Fcntl qw(:flock SEEK_END);
use File::Path qw(make_path);
use POSIX qw(setsid);

use constant { LOST => 3, LONGEST => 200_000 };

my ($word, $folder, @rest) = @ARGV;
my %words = (run => \&run, wait => \&wait_for, seal => \&seal, stop => \&stop);
my $action = $words{ $word // '' };
die "Usage: detach.pl run|wait|seal|stop FOLDER ...\n" unless $action && length($folder // '');
umask 077;
exit $action->(@rest);

sub run {
    my @words = @_;
    make_path($folder);
    unless (-e "$folder/claim") {
        # The end of this pipe says that the program works, or that it does not start.
        pipe(my $ready, my $tell) or die "no pipe: $!";
        my $child = fork() // die "no process: $!";
        if (!$child) {
            close $ready;
            keep($tell, @words);
            POSIX::_exit(0);
        }
        close $tell;
        waitpid $child, 0;
        my $nothing = <$ready>;
    }
    return wait_for();
}

# This process has its own session and no parent, so the end of Koba does not end it.
sub keep {
    my ($tell, $run, $seconds, @command) = @_;
    setsid();
    $SIG{HUP} = $SIG{INT} = 'IGNORE';
    my $parent = $$;
    return if fork() // die "no process: $!";
    # Until its parent ended, this process is still a part of the tree that Koba can end.
    select(undef, undef, undef, 0.01) while getppid() == $parent;
    open(STDIN,  '<', '/dev/null');
    open(STDOUT, '>', '/dev/null');
    open(STDERR, '>', '/dev/null');

    my $lock = handle('>>') or return;
    return unless flock $lock, LOCK_EX | LOCK_NB;
    return if -e "$folder/closed" || -e "$folder/claim";

    # run.pl ends the program and its children when this pipe closes, also when somebody kills this process.
    pipe(my $input, my $open) or return;
    my $stopped = 0;
    $SIG{TERM} = sub { $stopped = 1; close $open };
    save('claim', $$);
    my $pid = fork();
    return unless defined $pid;
    if (!$pid) {
        $SIG{$_} = 'DEFAULT' for qw(HUP INT TERM);
        open(STDIN, '<&', $input);
        open(STDOUT, '>', "$folder/output");
        open(STDERR, '>&', \*STDOUT);
        exec { $^X } $^X, $run, $seconds, '/dev/null', @command or POSIX::_exit(127);
    }
    close $input;
    close $tell;
    # A signal can end the wait before the program ends.
    1 while waitpid($pid, 0) != $pid;
    my $status = $? & 127 ? 128 + ($? & 127) : $? >> 8;
    save('status', $stopped ? 143 : $status);
    return;
}

sub wait_for {
    my $lock = handle('<') or return LOST;
    1 until flock $lock, LOCK_SH;
    return LOST unless -e "$folder/status";
    if (open(my $out, '<:raw', "$folder/output")) {
        my $size = -s $out;
        seek $out, -LONGEST, SEEK_END if $size > LONGEST;
        local $/;
        print <$out> // '';
    }
    return 0;
}

sub seal {
    make_path($folder);
    save('closed', '');
    my $lock = handle('>>') or die "no lock: $!";
    # The one that has the lock now writes its claim, or it ends.
    until (flock $lock, LOCK_EX | LOCK_NB) {
        return 0 if -e "$folder/claim";
        select(undef, undef, undef, 0.01);
    }
    return -e "$folder/claim" ? 0 : LOST;
}

sub stop {
    return 0 if seal();
    my $lock = handle('<') or return 0;
    for my $try (0 .. 200) {
        return 0 if flock $lock, LOCK_SH | LOCK_NB;
        # The lock says that this process still works, so its number is right.
        if ($try % 100 == 0 && open(my $claim, '<', "$folder/claim")) {
            my $pid = <$claim> // '';
            kill $try == 200 ? 'KILL' : 'TERM', $pid if $pid =~ /\A[1-9]\d+\z/;
        }
        select(undef, undef, undef, 0.05);
    }
    return 1;
}

sub handle { open(my $lock, $_[0], "$folder/lock") or return; return $lock }

sub save {
    my ($name, $text) = @_;
    open(my $out, '>', "$folder/$name.new") or die "no file: $!";
    print $out $text;
    close $out or die "no file: $!";
    rename "$folder/$name.new", "$folder/$name" or die "no file: $!";
    return;
}
