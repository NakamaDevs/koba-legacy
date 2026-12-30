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

# Each part writes the result of each test to this folder (test/support/test_results.ex), and this script
# writes `run.json` at the end. scripts/specs.pl and scripts/measure.pl read them. The folder is in this
# copy, and a value of the environment does not change it. So a run inside a test never writes to the
# folder of the real run.
require Cwd;
require Digest::SHA;
require JSON::PP;
my $results = Cwd::getcwd() . '/tmp/test-results';
my ($started, %seconds) = (time);

# The commit and the changes that are not in a commit. An equal text means equal files.
sub content {
    my $head = qx(git rev-parse --verify HEAD 2>/dev/null);
    return '' if $? || $head !~ /\A([0-9a-f]{40,64})\s*\z/;
    my $commit = $1;
    my $changes = qx(git --no-optional-locks status --porcelain -z --untracked-files=all 2>/dev/null);
    return '' if $?;
    return $commit if $changes eq '';
    my $difference = qx(git --no-optional-locks diff HEAD 2>/dev/null);
    return '' if $?;
    return "$commit+" . Digest::SHA::sha256_hex($changes . $difference);
}

# A file of an older run is never the proof of this run.
sub new_results {
    require File::Path;
    File::Path::make_path($results);
    unlink glob("'$results'/part-*.jsonl"), "$results/run.json", "$results/specs.json";
    return content();
}

sub record_run {
    my ($before, $status, $stop) = @_;
    my $after = content();
    my %run = (
        parts => 0 + $parts,
        # scripts/related.pl gives only some files. Then the run is not the complete one.
        complete => $ENV{KOBA_TEST_FILES} ? JSON::PP::false() : JSON::PP::true(),
        content => $before ne '' && $before eq $after ? $before : '',
        started => 0 + $started,
        seconds => time - $started,
        stopped => $stop ? JSON::PP::true() : JSON::PP::false(),
        status => { map { $_ => 0 + $status->{$_} } keys %$status },
        part_seconds => { map { $_ => 0 + $seconds{$_} } keys %seconds },
        databases => { %database },
    );
    open(my $file, '>', "$results/run.json") or return;
    print {$file} JSON::PP->new->canonical->encode(\%run), "\n";
    close $file;
    remember(\%run) if $run{content} ne '' && !$stop;
    return;
}

# One line for each run in tmp/test-history.jsonl: the files, the seconds, and the tests that failed. A test
# that fails and then passes for the same files is not reliable. `Koba.Delivery.Slow` reads this (#54).
sub remember {
    my ($run) = @_;
    my ($tests, @failed) = (0);
    for my $path (glob("'$results'/part-*.jsonl")) {
        open(my $lines, '<', $path) or next;
        while (my $line = <$lines>) {
            my $test = eval { JSON::PP::decode_json($line) } or next;
            $tests++;
            push @failed, "$test->{file}: $test->{name}" if ($test->{state} // '') =~ /\A(?:failed|invalid)\z/;
        }
        close $lines;
    }
    my $history = "$results/../test-history.jsonl";
    my @old;
    if (open(my $file, '<', $history)) { @old = <$file>; close $file }
    # The newest 300 runs.
    splice(@old, 0, @old - 299) if @old > 299;
    my $line = JSON::PP->new->canonical->encode({ content => $run->{content}, started => $run->{started},
        seconds => $run->{seconds}, complete => $run->{complete}, tests => $tests,
        failed => [ sort @failed ] });
    open(my $file, '>', "$history.$$") or return;
    print {$file} @old, "$line\n";
    close $file;
    rename("$history.$$", $history);
    return;
}
my $content = new_results();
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
    # Without Docker, the server of the tests is a local one on the same port, for example in a virtual
    # machine of Koba (#118). See scripts/db_start.pl.
    my @psql = qw(docker compose exec -T postgres-test psql -q -U postgres);
    unless (grep { -x "$_/docker" } split /:/, $ENV{PATH} // '') {
        @psql = qw(psql -q -h localhost -p 54392 -U postgres -d postgres);
        $ENV{PGPASSWORD} = 'postgres';
    }
    for my $try (1 .. 3) {
        sleep 1 if $try > 1;
        @left = grep { system(@psql, '-c', qq(drop database if exists "$_" with (force))) != 0 } @left;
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
        $ENV{KOBA_TEST_RESULTS} = $results;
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
        $seconds{$number} = time - $started;
    }
}

# --- The end ---

record_run($content, \%status, $stopped);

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
