# Measures the complete check: the same command for the start and for the end of a change (#153, K89-AC1).
#
#   perl scripts/measure.pl NAME [RUNS]
#
# NAME is a short word for the measurement, for example `start` or `end`. RUNS is 3 without a value.
# Each run starts `mise run verify`, and writes evidence/k89/NAME-N.json: the seconds of the complete
# check and of each part of the tests, the 20 slowest test files, the number of tests, the failures, the
# load of the computer, and the status. KOBA_MEASURE_COMMAND gives another command, for a test of this
# script. KOBA_MEASURE_FOLDER gives another folder.
#
# A run does not count when another complete check worked on the computer during it. The file then has
# `"counted": false`, and the run does not start again by itself: start the measurement again when the
# computer is free. The last line of the output is the middle value of the runs that count.
use strict;
use warnings;
use JSON::PP;
use POSIX qw(WNOHANG);

my ($name, $runs) = (shift // '', shift // 3);
die "usage: measure.pl NAME [RUNS]\n" unless $name =~ /\A[a-z0-9][a-z0-9-]{0,30}\z/ && $runs =~ /\A[1-9]\d?\z/ && !@ARGV;

my @command = split ' ', $ENV{KOBA_MEASURE_COMMAND} // 'mise run verify';
my $folder = $ENV{KOBA_MEASURE_FOLDER} // 'evidence/k89';
my $results = 'tmp/test-results';
my $json = JSON::PP->new->canonical->pretty;
$| = 1;
# A measurement runs each check, also when the check passed for these files before.
$ENV{KOBA_VERIFY_FRESH} = 1;

system('mkdir', '-p', $folder) == 0 or die "Cannot make $folder.\n";
my @seconds;

for my $run (1 .. $runs) {
    print "Run $run of $runs: @command\n";
    my %record = (name => $name, run => $run, command => "@command", started => time, load_before => load());
    my $others = others();
    my $output = '';

    pipe(my $out, my $in) or die "no pipe: $!";
    my $pid = fork() // die "no process: $!";
    if ($pid == 0) {
        close $out;
        open(STDOUT, '>&', $in);
        open(STDERR, '>&', $in);
        { no warnings; exec { $command[0] } @command; }
        POSIX::_exit(127);
    }
    close $in;
    # The output of a complete check is long. Only its end is useful here.
    while (my $line = <$out>) {
        $output = substr($output . $line, -20_000);
        $others ||= others() if $. % 200 == 0;
    }
    close $out;
    waitpid($pid, 0);
    my $status = $? & 127 ? 128 + ($? & 127) : $? >> 8;
    $others ||= others() || ($output =~ /Another complete check works on this computer/ ? 1 : 0);

    $record{seconds} = time - $record{started};
    $record{status} = $status;
    $record{load_after} = load();
    $record{counted} = $others ? JSON::PP::false : JSON::PP::true;
    %record = (%record, tests($record{started}));
    $record{failures} //= $status ? undef : 0;

    open(my $file, '>', "$folder/$name-$run.json") or die "Cannot write to $folder.\n";
    print {$file} $json->encode(\%record);
    close $file;

    printf "Run %d: %d seconds, status %d, %s tests, %s\n", $run, $record{seconds}, $status,
        $record{tests} // 'unknown', $others ? 'NOT COUNTED: another complete check worked' : 'counted';
    push @seconds, $record{seconds} if !$others && $status == 0;
}

@seconds = sort { $a <=> $b } @seconds;
if (@seconds == $runs) {
    print "Middle value of $runs runs: $seconds[ $#seconds / 2 ] seconds\n";
    exit 0;
}
print 'Only ' . scalar(@seconds) . " of $runs runs passed and count. This is not a measurement.\n";
exit 1;

# Another complete run of the tests on this computer, in each folder.
sub others {
    my %parent;
    my @found;
    for (`ps -axo pid=,ppid=,command=`) {
        my ($pid, $ppid, $command) = /^\s*(\d+)\s+(\d+)\s+(.*)$/ or next;
        $parent{$pid} = $ppid;
        push @found, $pid if $command =~ m{scripts/test_run\.pl\s+\d+} && $command !~ /\bps\b/;
    }
    for my $pid (@found) {
        my ($up, $mine) = ($pid, 0);
        for (1 .. 30) {
            if ($up == $$) { $mine = 1; last }
            $up = $parent{$up} // last;
        }
        return 1 unless $mine;
    }
    return 0;
}

sub load {
    my ($text) = `uptime` =~ /load averages?:\s*([0-9.,]+)/;
    $text //= '';
    $text =~ tr/,/./;
    return $text eq '' ? undef : 0 + $text;
}

# The numbers of the result files of scripts/test_run.pl. Without these files, the numbers are not known.
sub tests {
    my ($since) = @_;
    my $run = eval {
        open(my $file, '<', "$results/run.json") or die;
        local $/;
        decode_json(scalar <$file>);
    };
    # The files of an older run are not the numbers of this one.
    return () unless ref $run eq 'HASH' && ($run->{started} // 0) >= $since;
    my (%file, %state, $tests);
    for my $path (glob("'$results'/part-*.jsonl")) {
        open(my $lines, '<', $path) or next;
        while (my $line = <$lines>) {
            my $test = eval { decode_json($line) } or next;
            $tests++;
            $state{ $test->{state} // 'unknown' }++;
            $file{ $test->{file} // 'unknown' } += ($test->{microseconds} // 0);
        }
        close $lines;
    }
    my @slow = (sort { $file{$b} <=> $file{$a} || $a cmp $b } keys %file)[0 .. 19];
    return (
        tests => $tests // 0,
        failures => ($state{failed} // 0) + ($state{invalid} // 0),
        skipped => ($state{skipped} // 0) + ($state{excluded} // 0),
        part_seconds => $run->{part_seconds},
        test_seconds => $run->{seconds},
        content => $run->{content},
        slowest_files => [ map { { file => $_, seconds => sprintf('%.1f', $file{$_} / 1e6) + 0 } } grep { defined } @slow ],
    );
}
