# Runs all parts of the tests at the same time, each one in its own new database.
#
#   perl scripts/test_run.pl PARTS
#
# All parts run to their end, also when one fails. The names of the failed tests come last, because
# Koba keeps only the last 6,000 characters of a check.
#
# At the end, the guard ends all processes of the parts and removes their databases. It is a process
# of its own, outside this tree and its group, and it waits for the end of this script. So it does its
# work also when this script gets a signal, or when somebody kills it.
use strict;
use warnings;
use Errno qw(EINTR);
use IO::Handle;
use POSIX qw(WNOHANG setsid);

my $parts = shift // '';
die "usage: test_run.pl PARTS\n" unless $parts =~ /^[1-9]\d*$/;

# The longest list of failed tests, and the longest end of a part that names no failed test, in bytes.
my ($LIST, $TAIL) = (3_000, 500);

my %database = map { $_ => "koba_test_verify_${_}_$$" } 1 .. $parts;
my $parent = getppid();
my $stopped = 0;

$| = 1;
$SIG{PIPE} = 'IGNORE';
$SIG{$_} = sub { my %number = (HUP => 1, INT => 2, TERM => 15); $stopped ||= $number{ $_[0] } }
    for qw(HUP INT TERM);
# The end of a part ends the wait of `select` at once.
$SIG{CHLD} = sub { };

# --- The guard ---

sub processes {
    my %all;
    for (`ps -axo pid=,ppid=,stat=`) {
        my ($pid, $ppid, $state) = split;
        $all{$pid} = $ppid unless $state =~ /^Z/;
    }
    return \%all;
}

# These processes and all their children, in all process groups.
sub trees {
    my $all = processes();
    my %children;
    push @{ $children{ $all->{$_} } }, $_ for keys %$all;
    my @found = grep { exists $all->{$_} } @_;
    for (my $i = 0; $i < @found; $i++) { push @found, @{ $children{ $found[$i] } || [] } }
    return @found;
}

sub gone_in {
    my ($seconds, @pids) = @_;
    for (1 .. $seconds * 10) {
        my $all = processes();
        return 1 unless grep { exists $all->{$_} } @pids;
        select(undef, undef, undef, 0.1);
    }
    return 0;
}

sub end_all {
    my @parts = @_;
    return 1 unless @parts;
    my %found = map { $_ => 1 } trees(@parts);
    kill 'TERM', keys %found;
    kill 'TERM', -$_ for @parts;
    gone_in(2, keys %found);
    # A part can start a process after the first look.
    $found{$_} = 1 for trees(@parts);
    kill 'KILL', keys %found;
    kill 'KILL', -$_ for @parts;
    return gone_in(5, keys %found);
}

# Gives the databases that stay. Each one has its own call, because psql gives only the status of the
# last command.
sub remove_databases {
    my @left = sort values %database;
    for my $try (1 .. 3) {
        sleep 1 if $try > 1;
        @left = grep {
            system(qw(docker compose exec -T postgres-test psql -q -U postgres),
                '-c', qq(drop database if exists "$_" with (force))) != 0
        } @left;
        last unless @left;
    }
    return @left;
}

sub guard {
    my ($control, $done) = @_;
    $SIG{$_} = 'IGNORE' for qw(HUP INT TERM);
    $SIG{CHLD} = 'DEFAULT';
    open(STDIN, '<', '/dev/null');
    open(STDOUT, '>', '/dev/null');
    open(STDERR, '>', '/dev/null');

    # Each part writes its number at its start, and the script writes it with a minus after its end.
    # The input ends when the script ends.
    my %open;
    while (my $line = <$control>) {
        $line =~ /^(-?)(\d+)$/ or next;
        $1 ? delete $open{$2} : ($open{$2} = 1);
    }
    my $ended = end_all(keys %open);
    my @left = remove_databases();
    syswrite($done, "A process of the tests did not end.\n") unless $ended;
    syswrite($done, "A test database stays: @left\n") if @left;
}

# Perl closes these pipes in each program that starts, so only this script keeps the guard waiting.
pipe(my $control_out, my $control) or die "no pipe: $!";
pipe(my $done, my $done_in) or die "no pipe: $!";
$control->autoflush(1);

my $between = fork() // die "no process: $!";
if ($between == 0) {
    setsid();
    my $guard = fork() // POSIX::_exit(1);
    POSIX::_exit(0) if $guard;
    close $control;
    close $done;
    guard($control_out, $done_in);
    POSIX::_exit(0);
}
waitpid($between, 0) == $between && $? == 0 or die "no guard\n";
close $control_out;
close $done_in;

# --- The parts ---

my (%part, %status);

for my $number (1 .. $parts) {
    pipe(my $out, my $in) or die "no pipe: $!";
    my $pid = fork() // die "no process: $!";
    if ($pid == 0) {
        setpgrp(0, 0);
        $SIG{$_} = 'DEFAULT' for qw(HUP INT TERM PIPE CHLD);
        syswrite($control, "$$\n");
        $ENV{KOBA_TEST_DATABASE} = $database{$number};
        open(STDIN, '<', '/dev/null');
        open(STDOUT, '>&', $in);
        open(STDERR, '>&', $in);
        { no warnings; exec 'sh', 'scripts/test_part.sh', $number, $parts; }
        POSIX::_exit(127);
    }
    close $in;
    $out->blocking(0);
    $part{$number} = { pid => $pid, out => $out, rest => '', tail => '', failed => [] };
}

sub line {
    my ($number, $line) = @_;
    my $part = $part{$number};
    print "[$number] $line\n";
    $line =~ s/\e\[[0-9;?]*[A-Za-z]//g;
    $part->{tail} = substr("$part->{tail}$line\n", -$TAIL) if $line =~ /\S/;
    # ExUnit writes "  1) test NAME (MODULE)", and the file in the next line.
    if ($line =~ /^\s+\d+\) (.+)/) {
        push @{ $part->{failed} }, { name => substr($1, 0, 200), file => '' };
        $part->{open} = 1;
    } elsif (delete $part->{open} && $line =~ /^\s+(\S+\.exs:\d+)\s*$/) {
        $part->{failed}[-1]{file} = "$1 ";
    }
}

# Gives 0 when the output ended.
sub read_part {
    my ($number) = @_;
    my $part = $part{$number};
    return 0 unless $part->{out};
    while (1) {
        my $size = sysread($part->{out}, my $text, 65_536);
        next if !defined $size && $! == EINTR;
        return 1 unless defined $size;
        if ($size == 0) { close delete $part->{out}; return 0 }
        $part->{rest} .= $text;
        line($number, $1) while $part->{rest} =~ s/^([^\n]*)\n//;
    }
}

while (keys %status < $parts) {
    # The program that started this script can end without a signal to it.
    $stopped ||= 15 if getppid() != $parent;
    last if $stopped;

    my $ready = '';
    for (values %part) { vec($ready, fileno($_->{out}), 1) = 1 if $_->{out} }
    # The end of a part can come directly before this line, so look again.
    select($ready, undef, undef, 0.5);

    for my $number (grep { !exists $status{$_} } 1 .. $parts) {
        my $part = $part{$number};
        my $ended = waitpid($part->{pid}, WNOHANG) == $part->{pid};
        my $status = $?;
        read_part($number);
        next unless $ended;
        # A process that the part left behind.
        kill 'TERM', -$part->{pid};
        syswrite($control, "-$part->{pid}\n");
        # A process that the part left behind can hold the output open. Nothing reads it now, so `select` would
        # come back at once each time, and this loop would fill the memory until the last part ends.
        close delete $part->{out} if $part->{out};
        line($number, $part->{rest}) if length $part->{rest};
        $status{$number} = $status & 127 ? 128 + ($status & 127) : $status >> 8;
    }
}

# --- The end ---

# The guard starts now. Take the parts that it ends, and wait for its answer.
close $control;
my $problems = '';
while (1) {
    my $size = sysread($done, $problems, 4_096, length $problems);
    last if defined $size ? $size == 0 : $! != EINTR;
}
1 while waitpid(-1, WNOHANG) > 0;

my @bad = grep { ($status{$_} // 1) != 0 } 1 .. $parts;
my (@failed, $text);
for my $number (@bad) {
    push @failed, map { "  [$number] $_->{file}$_->{name}\n" } @{ $part{$number}{failed} };
}
if (@bad) {
    $text = "\n";
    for my $number (@bad) {
        next if @{ $part{$number}{failed} } || !exists $status{$number};
        $text .= "The end of part $number, which names no failed test:\n$part{$number}{tail}\n";
    }
    if (@failed) {
        my ($list, $shown) = ('', 0);
        for (@failed) {
            last if length($list) + length($_) > $LIST;
            $list .= $_;
            $shown++;
        }
        $list .= '  and ' . (@failed - $shown) . " more\n" if $shown < @failed;
        $text .= "Failed tests: " . @failed . "\n$list";
    }
    $text .= "Part $_ of $parts: "
        . (exists $status{$_} ? "status $status{$_}" : 'stopped') . "\n" for @bad;
    print $text;
}
print $problems;

exit 128 + $stopped if $stopped;
exit $status{ $bad[0] } if @bad;
exit($problems ? 1 : 0);
