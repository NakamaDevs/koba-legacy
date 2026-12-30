# Runs a server, a test suite, or another long command of a ticket in a named tab. In Rex it is a tab of the
# session of the ticket. Headless, it is a separate process with a log. See issue #34.
#
#   tab start NAME -- COMMAND    starts the command in the worktree, or says that it already works
#   tab wait NAME --text TEXT    waits until the output has this text
#   tab wait NAME --end          waits for the end, and gives the exit status of the command
#   tab read NAME [--lines N]    the last 40 lines, or up to 200
#   tab stop NAME                ends the command of this tab
#   tab list                     the tabs of this ticket
#
# `wait` has the option --seconds, with 100 as the default and 540 as the maximum. At the limit the status
# is 124, and the command goes on.
#
# The folder of the run has `tabs.jsonl`, with the name, the ID, the start, and the end of each tab. The command
# and the output are not there, because they can have a secret. The variables KOBA_TAB_HOME (the folder of the
# run) and KOBA_TAB_FOLDER (the worktree) come from the program `tab` that Koba writes.
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use Fcntl qw(:flock);
use JSON::PP;
use POSIX qw(setsid WNOHANG);

use constant { LINES => 40, MOST_LINES => 200, BYTES => 8000, WAIT => 100, MOST_WAIT => 540 };

my $home   = $ENV{KOBA_TAB_HOME}   // die "tab: Koba did not start this program\n";
my $folder = $ENV{KOBA_TAB_FOLDER} // '.';
my $json   = JSON::PP->new->utf8->canonical;
my ($word, @rest) = @ARGV;
my %words = (start => \&start, wait => \&wait_for, read => \&read_tab, stop => \&stop, list => \&list);
my $action = $words{ $word // '' } or usage();
umask 077;
$| = 1;
exit $action->(@rest);

sub usage {
    print STDERR "Usage: tab start NAME -- COMMAND | tab wait NAME --text TEXT|--end [--seconds N] | "
        . "tab read NAME [--lines N] | tab stop NAME | tab list\n";
    exit 2;
}

sub fail { print STDERR "tab: $_[0]\n"; exit($_[1] // 1) }

# A name that starts with a digit is for a step.
sub name {
    my ($name) = @_;
    fail('A name has small letters, digits, and "-", and starts with a letter, for example "server".', 2)
        unless defined $name && $name =~ /\A[a-z][a-z0-9-]{0,30}\z/;
    return $name;
}

sub start {
    my $name = name(shift);
    my $mark = shift // '';
    fail('Write the command after "--", for example: tab start server -- mise run server', 2)
        unless $mark eq '--' && @_;
    my $command = join ' ', @_;
    if (my $reason = refused($command)) { fail($reason, 13) }
    my $hash = sha256_hex($command);

    my $lock = lock_file();
    my $old  = current($name);
    if ($old && alive($old)) {
        if ($old->{hash} eq $hash) {
            print "The tab $name already works with this command. Koba uses it again.\n";
            return 0;
        }
        fail("The tab $name works with a different command. Stop it first: tab stop $name");
    }
    # The old command ended, so the new one takes its name. Only the ID that this program saved closes.
    close_rex($old) if $old && $old->{kind} eq 'rex';

    my $entry = session() ? start_rex($name, $command) : start_process($name, $command);
    record({ %$entry, event => 'start', name => $name, hash => $hash, at => time });
    close $lock;
    print "The tab $name started.\n";
    return 0;
}

sub wait_for {
    my $name = name(shift);
    my ($text, $end, $seconds) = (undef, 0, WAIT);
    while (defined(my $option = shift)) {
        if    ($option eq '--text')    { $text    = shift }
        elsif ($option eq '--end')     { $end     = 1 }
        elsif ($option eq '--seconds') { $seconds = shift // '' }
        else                           { usage() }
    }
    usage() unless $end xor defined $text;
    fail('The seconds must be a number.', 2) unless $seconds =~ /\A\d+\z/;
    $seconds = MOST_WAIT if $seconds > MOST_WAIT;
    my $entry = current($name) or fail("Koba does not know a tab with the name $name.");
    my $until = time + $seconds;

    while (1) {
        my $output = output($entry);
        my $works  = alive($entry);
        if (defined $text && index($output, $text) >= 0) {
            print last_lines($output, LINES);
            return 0;
        }
        if (!$works) {
            my $status = status($entry);
            print last_lines(output($entry), LINES);
            return $status // 1 if $end;
            print STDERR "tab: The command of $name ended before it wrote this text.\n";
            return 1;
        }
        if (time >= $until) {
            print last_lines($output, LINES);
            print STDERR "tab: The command of $name still works. You can wait again.\n";
            return 124;
        }
        select(undef, undef, undef, 1);
    }
}

sub read_tab {
    my $name  = name(shift);
    my $lines = LINES;
    while (defined(my $option = shift)) {
        if ($option eq '--lines') { $lines = shift // '' }
        else                      { usage() }
    }
    fail('The lines must be a number.', 2) unless $lines =~ /\A\d+\z/ && $lines > 0;
    $lines = MOST_LINES if $lines > MOST_LINES;
    my $entry = current($name) or fail("Koba does not know a tab with the name $name.");
    print last_lines(output($entry), $lines);
    return 0;
}

sub stop {
    my $name  = name(shift);
    my $lock  = lock_file();
    my $entry = current($name) or fail("Koba does not know a tab with the name $name.");
    if ($entry->{ended}) { print "The tab $name already ended.\n"; return 0 }
    if   ($entry->{kind} eq 'rex') { close_rex($entry) }
    else                           { end_process($entry) }
    record({ event => 'end', name => $name, id => $entry->{id}, at => time, status => scalar status($entry) });
    print "The tab $name stopped.\n";
    return 0;
}

sub list {
    my %tabs = tabs();
    print "No tab of this ticket works.\n" unless %tabs;
    for my $name (sort keys %tabs) {
        my $entry = $tabs{$name};
        my $state = $entry->{ended} ? 'ended' : alive($entry) ? 'works' : 'ended';
        print "$name $state\n";
    }
    return 0;
}

## The file

my $held;

sub lock_file {
    open($held, '>>', "$home/tabs.lock") or fail("Koba cannot write in $home.");
    flock($held, LOCK_EX);
    return $held;
}

sub record {
    open(my $out, '>>', "$home/tabs.jsonl") or fail("Koba cannot write in $home.");
    syswrite($out, $json->encode($_[0]) . "\n");
    close $out;
}

# The newest start of each name, with `ended` when its end is in the file.
sub tabs {
    my %tabs;
    open(my $in, '<', "$home/tabs.jsonl") or return;
    while (my $line = <$in>) {
        my $entry = eval { $json->decode($line) };
        next unless ref $entry eq 'HASH' && defined $entry->{name};
        if (($entry->{event} // '') eq 'start') { $tabs{ $entry->{name} } = $entry }
        elsif (($entry->{event} // '') eq 'end') {
            my $tab = $tabs{ $entry->{name} };
            $tab->{ended} = $entry->{at} if $tab && ($tab->{id} // '') eq ($entry->{id} // '');
        }
    }
    return %tabs;
}

sub current { my %tabs = tabs(); return $tabs{ $_[0] } }

## The rules

# Why this command does not start, or nothing. Only Koba pushes, releases, and deploys. This stops a mistake
# and not an attack.
sub refused {
    my ($command) = @_;
    my $start = qr/(?:\A|[;&|({`"'\n])\s*(?:(?:env|exec|time|nohup|sudo|sh|bash|zsh|\w+=\S*)\s+)*(?:[^\s;|&"']*\/)?/;
    my $text  = 'Only Koba pushes, merges, releases, and deploys, after it checked the evidence. '
        . 'A tab does not start this command.';
    return $text if $command =~ /\bgit\b[^\n;|&]*\bpush\b/;
    return 'A tab does not start gh, rex, or claude.' if $command =~ /$start(?:gh|rex|claude)(?:\s|\z)/;
    open(my $in, '<', "$home/refused") or return;
    while (my $program = <$in>) {
        my @words = split ' ', $program or next;
        $words[0] =~ s{\A\./}{};
        my $pattern = join '\s+', map { quotemeta } @words;
        return $text if $command =~ /$start(?:\.\/)?$pattern(?![\w.\/:-])/;
    }
    return;
}

## Rex

# The session of the ticket, when this run works in Rex and Koba gave its ID.
sub session {
    return unless -e "$home/session";
    open(my $in, '<', "$home/session") or return;
    my $id = <$in> // '';
    chomp $id;
    return $id =~ /\A[A-Za-z0-9][A-Za-z0-9:_-]{0,159}\z/ ? $id : undef;
}

# The output and the status of a Rex command. It has no shell, so no word of it is code.
sub call {
    my @command = @_;
    my $pid = open(my $out, '-|');
    fail('Koba cannot start a program.') unless defined $pid;
    if (!$pid) {
        open(STDERR, '>&', \*STDOUT);
        { no warnings; exec @command; }
        POSIX::_exit(127);
    }
    my $text = do { local $/; <$out> } // '';
    close $out;
    return ($text, $? >> 8);
}

sub start_rex {
    my ($name, $command) = @_;
    my $session = session();
    my ($text, $status) = call('rex', 'window', 'new', '-s', $session, $name, '--focus=false',
        '--keep-open', '--json', '--', 'sh', '-c', 'cd "$0" && exec sh -c "$1"', $folder, $command);
    fail("Rex did not start the tab. $text") if $status;
    $text =~ s/\A[^{]*//;
    my $made = eval { $json->decode($text) };
    my $block = ref $made eq 'HASH' ? $made->{block_id} // ($made->{block_ids} || [])->[0] : undef;
    fail('Rex gave an answer that Koba does not know.') unless defined $block && !ref $block;
    return { kind => 'rex', session => $session, window => $made->{window_id}, id => $block };
}

sub process_of {
    my ($entry) = @_;
    my ($text, $status) = call('rex', 'block', 'call', '-s', $entry->{session}, '-b', $entry->{id}, 'process');
    return if $status;
    $text =~ s/\A[^{]*//;
    my $data = eval { $json->decode($text) };
    return ref $data eq 'HASH' ? $data : undef;
}

sub close_rex {
    my ($entry) = @_;
    call('rex', 'block', 'close', '-s', $entry->{session}, $entry->{id});
}

## A process without Rex

sub start_process {
    my ($name, $command) = @_;
    mkdir "$home/tabs";
    my $id  = time . "-$$";
    my $log = "$home/tabs/$name-$id.log";
    pipe(my $ready, my $tell) or fail('Koba cannot start a program.');
    my $child = fork() // fail('Koba cannot start a program.');
    if (!$child) {
        close $ready;
        # The command must not keep the lock of this program.
        close $held if $held;
        # Its own session, so the end of the step does not end it.
        setsid();
        $SIG{HUP} = 'IGNORE';
        open(STDIN,  '<', '/dev/null');
        open(STDOUT, '>', $log) or POSIX::_exit(126);
        open(STDERR, '>&', \*STDOUT);
        chdir $folder or POSIX::_exit(126);
        my $keeper = fork() // POSIX::_exit(126);
        if ($keeper) { syswrite($tell, "$keeper\n"); POSIX::_exit(0) }
        close $tell;
        my $program = fork() // POSIX::_exit(126);
        if (!$program) { { no warnings; exec 'sh', '-c', $command; } POSIX::_exit(127) }
        waitpid $program, 0;
        my $status = $? & 127 ? 128 + ($? & 127) : $? >> 8;
        if (open(my $out, '>', "$home/tabs/$name-$id.status")) { print $out "$status\n"; close $out }
        POSIX::_exit(0);
    }
    close $tell;
    my $keeper = <$ready> // '';
    waitpid $child, 0;
    chomp $keeper;
    fail('Koba could not start the command.') unless $keeper =~ /\A\d+\z/;
    return { kind => 'process', id => $id, pid => $keeper + 0, began => began($keeper) };
}

# The start time of a process. A number of a process can come again, and its start time does not.
sub began {
    my ($pid) = @_;
    my $text = `ps -o lstart= -p $pid 2> /dev/null` // '';
    $text =~ s/\A\s+|\s+\z//g;
    return $text;
}

sub end_process {
    my ($entry) = @_;
    return unless alive($entry);
    my %children;
    for (`ps -axo pid=,ppid=`) {
        my ($child, $parent) = split;
        push @{ $children{$parent} }, $child;
    }
    my @all = ($entry->{pid});
    for (my $i = 0; $i < @all; $i++) { push @all, @{ $children{ $all[$i] } || [] } }
    # The keeper last, so that it can write the status of the command.
    my @programs = grep { $_ != $entry->{pid} } @all;
    kill 'TERM', @programs;
    for (1 .. 50) {
        return unless grep { kill 0, $_ } @programs;
        select(undef, undef, undef, 0.1);
    }
    kill 'KILL', @all;
}

## Both kinds

sub alive {
    my ($entry) = @_;
    return 0 if $entry->{ended};
    if ($entry->{kind} eq 'rex') {
        my $process = process_of($entry) or return 0;
        return !defined $process->{last_exit};
    }
    return 0 unless ($entry->{pid} // '') =~ /\A\d+\z/;
    my $began = began($entry->{pid});
    return $began ne '' && $began eq ($entry->{began} // '');
}

sub status {
    my ($entry) = @_;
    if ($entry->{kind} eq 'rex') {
        my $process = process_of($entry) or return;
        my $exit = $process->{last_exit};
        $exit = $exit->{code} // $exit->{exit_code} // $exit->{status} if ref $exit eq 'HASH';
        return defined $exit && !ref $exit && $exit =~ /\A\d+\z/ ? $exit + 0 : undef;
    }
    open(my $in, '<', "$home/tabs/$entry->{name}-$entry->{id}.status") or return;
    my $status = <$in> // '';
    chomp $status;
    return $status =~ /\A\d+\z/ ? $status + 0 : undef;
}

sub output {
    my ($entry) = @_;
    if ($entry->{kind} eq 'rex') {
        my ($text) = call('rex', 'capture', '-s', $entry->{session}, '-b', $entry->{id}, '--trim');
        return $text;
    }
    open(my $in, '<:raw', "$home/tabs/$entry->{name}-$entry->{id}.log") or return '';
    # The end of a long log is enough.
    my $size = -s $in;
    seek($in, $size - 400_000, 0) if $size > 400_000;
    local $/;
    return <$in> // '';
}

# At most so many lines, and at most 8,000 bytes with the line end.
sub last_lines {
    my ($text, $count) = @_;
    my @lines = split /\n/, $text;
    @lines = @lines[ -$count .. -1 ] if @lines > $count;
    my $kept = join("\n", @lines);
    $kept = substr($kept, 1 - BYTES) if length($kept) >= BYTES;
    return length $kept ? "$kept\n" : '';
}
