# Runs the Codex session of one step, shows its stream as text, and gives its result to Koba. It is the same
# contract as claude.pl, for a profile with the adapter "codex".
#
#   perl codex.pl rex|headless ID start|resume NAME CLONE [MODEL]
#
# Its folder has prompt, schema.json, and event.pl. It works in the worktree. Codex uses its own sign-in, and
# this program never reads it. The sandbox of Codex lets it write only in the worktree and in the Git folder of
# the clone, and it has no network. Codex has its own conversation ID, which this program keeps in the file
# `thread`. A turn that the subscription refuses gives the error rate_limit, and Koba decides what comes next.
use strict;
use warnings;
use File::Basename;
use JSON::PP;
use POSIX ();

my ($place, $id, $how, $name, $clone, $model) = @ARGV;
my $run  = dirname(__FILE__);
my $json = JSON::PP->new->utf8;
my ($plain, $failure, $worked) = ('', undef, 0);
my %tokens;

umask 077;
$| = 1;
binmode(STDOUT, ':encoding(UTF-8)');

my $given = turn();
give($given);
if ($given->{handoff}) {
    show("\nResult: " . first($given->{handoff}{result}) . '. ' . first($given->{handoff}{summary}) . "\n");
    exit 0;
}
exit 1;

sub turn {
    open(my $file, '<:raw', "$run/schema.json") or die "Koba has no schema for this step\n";
    my $schema = do { local $/; <$file> };
    close $file;
    open(my $in, '<:raw', "$run/prompt") or die "Koba has no message for this step\n";
    my $prompt = do { local $/; <$in> };
    close $in;
    # Codex has stricter rules for a schema of its own, so the form of the result is a part of the message.
    $prompt .= "\n\nAt the end, your last message must be only one JSON object, without other text. It is "
        . "your result for Koba, and it must agree with this JSON Schema:\n$schema\n";
    open(my $out, '>:raw', "$run/codex-prompt") or die "Koba cannot write the message\n";
    print $out $prompt;
    close $out;
    unlink "$run/codex-last";

    my $thread = $how eq 'resume' ? saved_thread() : undef;
    return { error => 'ended', text => 'Koba has no conversation of Codex to resume for this step.' }
        if $how eq 'resume' && !$thread;

    my @options = ('--json', '--sandbox', 'workspace-write', '--add-dir', "$clone/.git",
        '--output-last-message', "$run/codex-last", length($model // '') ? ('--model', $model) : ());
    my @command = ('codex', 'exec', @options, $thread ? ('resume', $thread, '-') : ('-'));

    my $started = time;
    my $pid = open(my $from, '-|') // die "no process: $!\n";
    if ($pid == 0) {
        open(STDIN, '<', "$run/codex-prompt") or POSIX::_exit(126);
        open(STDERR, '>&', \*STDOUT)          or POSIX::_exit(126);
        { no warnings; exec @command; }
        POSIX::_exit(127);
    }
    while (my $line = <$from>) {
        chomp $line;
        line($line);
    }
    close $from;
    my $status = $? & 127 ? 128 + ($? & 127) : $? >> 8;
    return given($status, time - $started);
}

sub saved_thread {
    open(my $in, '<:raw', "$run/thread") or return;
    my $thread = <$in> // '';
    chomp $thread;
    return $thread =~ /\A[0-9a-fA-F-]{8,64}\z/ ? $thread : undef;
}

sub line {
    my ($line) = @_;
    my $data = $line =~ /^\{/ ? eval { $json->decode($line) } : undef;
    if (ref $data ne 'HASH') {
        $plain = substr("$plain$line\n", -4000);
        utf8::decode($line);
        return show("$line\n");
    }
    my $type = $data->{type} // '';
    if ($type eq 'thread.started' && ($data->{thread_id} // '') =~ /\A[0-9a-fA-F-]{8,64}\z/) {
        open(my $out, '>:raw', "$run/thread") or return;
        print $out "$data->{thread_id}\n";
        close $out;
        note('SessionStart', "Codex conversation $data->{thread_id}");
    }
    elsif ($type eq 'turn.completed') {
        my $usage = ref $data->{usage} eq 'HASH' ? $data->{usage} : {};
        $tokens{input}  += ($usage->{input_tokens} // 0);
        $tokens{output} += ($usage->{output_tokens} // 0);
    }
    elsif ($type eq 'turn.failed' || $type eq 'error') {
        my $error = ref $data->{error} eq 'HASH' ? $data->{error}{message} : $data->{message};
        $failure = first($error, 'Codex gave an error without a text.');
        utf8::decode($failure) unless utf8::is_utf8($failure);
        show("$failure\n");
    }
    elsif ($type eq 'item.completed' && ref $data->{item} eq 'HASH') { item($data->{item}) }
}

sub item {
    my ($item) = @_;
    my $kind = $item->{type} // '';
    if ($kind eq 'agent_message') {
        my $text = first($item->{text});
        return unless $text =~ /\S/;
        # The last message is the result, and Koba shows it from the handoff.
        return if $text =~ /\A\s*\{/;
        show("\n$text\n");
        note('say', $text);
    }
    elsif ($kind eq 'command_execution') {
        $worked = 1;
        one('', "\x{2192} " . first($item->{command}));
        one('  ', "\x{2717} status $item->{exit_code}")
            if defined $item->{exit_code} && $item->{exit_code} != 0;
    }
    elsif ($kind eq 'file_change') {
        $worked = 1;
        for my $change (ref $item->{changes} eq 'ARRAY' ? @{ $item->{changes} } : ()) {
            one('', "\x{2192} " . first($change->{kind}) . ' ' . first($change->{path}))
                if ref $change eq 'HASH';
        }
    }
}

# What the turn gives. No error and no handoff means that the agent forgot its result.
sub given {
    my ($status, $seconds) = @_;
    my %given = (seconds => $seconds, cost => 0);
    $given{tokens} = { input => $tokens{input} // 0, output => $tokens{output} // 0 } if %tokens;

    my $last = '';
    if (open(my $in, '<:raw', "$run/codex-last")) {
        $last = do { local $/; <$in> } // '';
        close $in;
    }
    my ($object) = $last =~ /(\{.*\})/s;
    my $handoff = defined $object ? eval { $json->decode($object) } : undef;

    if (defined $failure || $status != 0) {
        my $text = $failure // "Codex ended with the status $status. " . substr($plain, -500);
        $given{text}  = $text;
        $given{error} = $text =~ /usage limit|rate limit|quota|too many requests|429/i ? 'rate_limit'
            : $text =~ /not logged in|unauthorized|401|login/i ? 'authentication_failed'
            : $status == 127 ? 'ended'
            : 'session';
        $given{text} = 'Codex is not installed for this shell.' if $status == 127;
    }
    elsif (ref $handoff eq 'HASH') {
        $given{handoff} = $handoff;
        $given{text}    = first($handoff->{summary});
    }
    else {
        (my $text = substr($last, -500)) =~ s/\A\s+|\s+\z//g;
        $given{error} = 'ended';
        $given{text}  = "Codex ended without a result that Koba can read. $text";
    }
    return \%given;
}

sub first { my ($text) = grep { defined && !ref && length } @_; return $text // '' }

sub one {
    my ($before, $text) = @_;
    $text =~ s/\s+/ /g;
    show($before . substr($text, 0, 300) . "\n");
}

sub note {
    my ($kind, $text) = @_;
    utf8::encode($text = substr($text, 0, 4000));
    system($^X, "$run/event.pl", $kind, $text);
}

sub give {
    open(my $out, '>:raw', "$run/result.json") or die "Koba cannot write the result\n";
    print $out $json->encode($_[0]);
    close $out;
    system($^X, "$run/event.pl", 'result', "$run/result.json");
}

# Control characters can change the terminal, and marks of direction can hide a text.
sub show {
    my ($text) = @_;
    $text =~ s/[^\P{Cc}\n\t]//g;
    $text =~ s/[\x{200e}\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}]//g;
    print $text;
}
