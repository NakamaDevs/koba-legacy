# Runs the Claude session of one step, shows its stream as text, and gives its result to Koba. See
# docs/specs/k23-steps-to-the-end.md.
#
#   perl claude.pl rex|headless ID start|resume NAME CLONE [MODEL]
#
# Its folder has prompt, schema.json, settings.json, and event.pl. It works in the worktree. On Rex it
# waits for a message after a turn without a result, and each line of the terminal is one message.
#
# The input of Claude Code stays open during a step. So the agent gets a message while it works: Koba writes
# one file for each message in the folder `messages`, and on Rex the owner types a line in the tab. A line
# that starts with `!` interrupts the current command. See docs/specs/k85-write-to-a-working-agent.md.
use strict;
use warnings;
use Cwd qw(getcwd);
use File::Basename;
use JSON::PP;
use POSIX qw(WNOHANG);

my ($place, $id, $how, $name, $clone, $model) = @ARGV;
my $run  = dirname(__FILE__);
my $json = JSON::PP->new->utf8;
# After these errors the same conversation goes on, but not after so many of them. Koba puts both here,
# from Koba.Work.Outcome. It also ends the attempt after two turns without a result.
my %again = map { $_ => 1 } qw(@AGAIN@);
my $turns = '@TURNS@';
# The seconds for a session that gave its result and does not end.
my $end = $ENV{KOBA_END} // 60;
# In seconds: the time between two looks at the commands, when a command that does nothing is told and when it
# ends, and when a command that works is told. See docs/specs/k43-end-a-command-that-waits.md.
my ($look, $silent, $dead, $long) = split / /, $ENV{KOBA_COMMANDS} // '10 300 600 1800';
my ($errors, $missing) = (0, 0);
my ($plain, $resets, $error, $result, $worked);
# The last result that agrees with the schema, and when it came. A later turn without one does not replace it.
my ($valid, $gave_at);
# The messages that Claude Code has now: its identifier of each one, with the name that Koba knows.
my (%given, %taken, $to_claude, $interrupted, $typed);
# The seconds that Koba waits for the commands in the background after a valid result, and for the proof of
# a message.
my ($grace, $proof) = ($ENV{KOBA_GRACE} // 10, 30);
# The last word of the subscription about its limit, or nothing.
my $limit;
# The model that Claude Code said last. It can change it by itself.
my $said = '';
# The source of the key that Claude Code said. See `says_pays`.
my $pays = '';

umask 077;
$| = 1;
binmode(STDOUT, ':encoding(UTF-8)');
# Claude Code can end while Koba writes a message to it.
$SIG{PIPE} = 'IGNORE';
mkdir "$run/messages";
known();

if (!trusted()) {
    my $text = "The owner did not say yet that Claude Code can trust this repository. Run `claude` one "
        . "time in $clone, and answer its question. Then go on.";
    utf8::decode($text);
    give({ error => 'not_trusted', text => $text });
    show("$text\n");
    exit 1;
}

while (1) {
    my $given = turn();
    # Koba can write the next message as soon as it has the line, and older keys must not mix with it.
    POSIX::tcflush(0, POSIX::TCIFLUSH()) if $place eq 'rex' && -t STDIN;
    give($given);
    farewell(), exit 0 if $given->{handoff};
    exit 1 if $place ne 'rex';

    if ($given->{error}) {
        $errors = $worked ? 1 : $errors + 1;
        exit 1 if !$again{ $given->{error} } || $errors >= $turns;
    }
    else { exit 1 if ++$missing >= 2 }

    show("\nKoba writes the next message here.\n");
    my $message;
    do { $message = <STDIN> // exit 1 } until $message =~ /\S/;
    open(my $out, '>:raw', "$run/prompt") or die "Koba cannot write the message\n";
    print $out $message;
    close $out;
    $how = 'resume';
}

# One turn, until its program ended. The next step uses the same worktree.
sub turn {
    ($plain, $resets, $error, $result, $worked) = ('', undef, undef, undef, 0);
    ($valid, $gave_at, $interrupted) = (undef, undef, 0);
    %given = ();
    open(my $file, '<:raw', "$run/schema.json") or die "Koba has no schema for this step\n";
    my $schema = do { local $/; <$file> };
    my @command = ('claude', '--print', ($how eq 'start' ? '--session-id' : '--resume'), $id,
        '--settings', "$run/settings.json", '--name', $name, '--output-format', 'stream-json',
        '--input-format', 'stream-json', '--replay-user-messages',
        '--verbose', '--json-schema', $schema, '--permission-mode', 'auto',
        '--permission-prompts', 'none', length($model // '') ? ('--model', $model) : ());
    # The second reviewer has no connector and no tool that writes. start.sh sets this, and its settings refuse
    # the same tools.
    push @command, '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}',
        '--disallowedTools', 'Bash Edit Write NotebookEdit WebFetch WebSearch Agent Task'
        if $ENV{KOBA_LOCKED};

    pipe(my $from, my $to) or die "no pipe: $!\n";
    pipe(my $input, $to_claude) or die "no pipe: $!\n";
    my $pid = fork() // die "no process: $!\n";
    if ($pid == 0) {
        close $to_claude;
        open(STDIN,  '<&', $input)       or POSIX::_exit(126);
        open(STDOUT, '>&', $to)          or POSIX::_exit(126);
        open(STDERR, '>&', $to)          or POSIX::_exit(126);
        # The second reviewer gets no secret of this computer. Claude Code keeps its own sign-in.
        if ($ENV{KOBA_LOCKED}) {
            delete @ENV{ grep { /TOKEN|SECRET|PASSWORD|CREDENTIAL|_KEY\b|\AGH_|\AGITHUB_|\AAWS_|\ALINEAR_|\ADISCORD_/i
                && !/\A(?:ANTHROPIC_|CLAUDE_)/ } keys %ENV };
        }
        { no warnings; exec @command; }
        POSIX::_exit(127);
    }
    close $to;
    close $input;
    { my $old = select($to_claude); $| = 1; select($old); }
    open(my $first, '<:raw', "$run/prompt") or die "Koba has no prompt for this step\n";
    tell_claude('prompt', do { local $/; <$first> }, 0);
    close $first;
    show("Type a line here to write to the agent while it works. A line that starts with ! interrupts its "
        . "command.\n") if $place eq 'rex' && -t STDIN;

    my ($buffer, $status, $last, $open) = ('', undef, time, 1);
    my ($looked, %commands) = (time);
    my ($keys, $checked) = ('', 0);
    while (1) {
        if ($to_claude && !defined $status) {
            if (time - $checked >= 1) { $checked = time; files() }
            $keys = typed($keys) if $place eq 'rex' && -t STDIN;
            # The agent gave its result. After a short time for its commands, Koba ends them and the session.
            if ($valid && defined $gave_at && time - $gave_at >= $grace && !waits_for_proof()) {
                close_input();
                $status = end_all($pid);
                last;
            }
            # A turn without a result. Claude Code ends by itself, after its commands in the background.
            close_input() if $result && !defined $gave_at && !waits_for_proof();
        }
        if (!defined $status && time - $looked >= $look) {
            # The computer can sleep between two looks, and this is not work.
            my $seconds = time - $looked;
            $seconds = 2 * $look if $seconds > 2 * $look;
            $looked = time;
            commands($pid, $seconds, \%commands);
        }
        my $ready = '';
        vec($ready, fileno($from), 1) = 1 if $open;
        if (select($ready, undef, undef, 0.2) > 0) {
            $last = time;
            $open = 0 unless sysread($from, $buffer, 65_536, length $buffer);
            while ((my $end = index($buffer, "\n")) >= 0) {
                line(substr($buffer, 0, $end));
                substr($buffer, 0, $end + 1) = '';
            }
        }
        # A server that a tool started can hold the pipe open after the end of Claude Code.
        elsif (defined $status) { last }
        # It has its result, so a wait for the watch of Koba would only lose it.
        elsif ($result && time - $last >= $end) {
            # The time starts again, because the next turn needs a moment for its first line.
            if (works()) { $last = time }
            else {
                kill 'TERM', $pid;
                for (1 .. 50) {
                    last if waitpid($pid, WNOHANG) == $pid && defined($status = $?);
                    select(undef, undef, undef, 0.1);
                }
                if (!defined $status) { kill 'KILL', $pid; waitpid($pid, 0); $status = $? }
                last;
            }
        }
        $status = $? if !defined $status && waitpid($pid, WNOHANG) == $pid;
    }
    line($buffer) if length $buffer;
    close_input();
    # The last turn that has a correct result is the result of the step.
    $result = $valid if $valid;
    return given($status & 127 ? 128 + ($status & 127) : $status >> 8);
}

# The messages that an earlier program of this attempt gave, and that the agent has.
sub known {
    open(my $in, '<:raw', "$run/events.jsonl") or return;
    while (my $line = <$in>) {
        my $event = eval { $json->decode($line) } or next;
        $taken{ $event->{text} } = 1 if ($event->{event} // '') eq 'got' && defined $event->{text};
    }
}

# Gives each new file of Koba to Claude Code. A file that is not complete waits for the next look.
sub files {
    opendir(my $folder, "$run/messages") or return;
    my @names = sort grep { /\.json\z/ } readdir $folder;
    closedir $folder;
    for my $name (@names) {
        next if $taken{$name};
        open(my $in, '<:raw', "$run/messages/$name") or next;
        my $message = eval { local $/; $json->decode(<$in>) };
        close $in;
        next unless ref $message eq 'HASH' && defined $message->{id} && defined $message->{text};
        $taken{$name} = 1;
        next if $taken{ $message->{id} };
        tell_claude("$message->{id}", "$message->{text}", $message->{interrupt} ? 1 : 0);
    }
}

# The lines that the owner typed in the tab. Each one is a message.
sub typed {
    my ($keys) = @_;
    my $ready = '';
    vec($ready, 0, 1) = 1;
    return $keys unless select($ready, undef, undef, 0) > 0;
    return $keys unless sysread(STDIN, $keys, 4096, length $keys);
    while ((my $end = index($keys, "\n")) >= 0) {
        my $text = substr($keys, 0, $end);
        substr($keys, 0, $end + 1) = '';
        next unless $text =~ /\S/;
        my $now = $text =~ s/\A\s*!\s*// ? 1 : 0;
        next unless $text =~ /\S/;
        my $key = 'tab-' . time . '-' . ++$typed;
        system($^X, "$run/event.pl", 'typed', $key, $now ? 'interrupt' : 'after', $text);
        utf8::decode($text);
        tell_claude($key, $text, $now);
    }
    return $keys;
}

# One message as one line of JSON. An interruption ends only the command that works now.
sub tell_claude {
    my ($key, $text, $now) = @_;
    return unless $to_claude;
    utf8::decode($text) unless utf8::is_utf8($text);
    my $uuid = uuid();
    if ($now) {
        $interrupted = 1;
        print {$to_claude} $json->encode({ type => 'control_request', request_id => "koba-$uuid",
            request => { subtype => 'interrupt' } }) . "\n";
        $text .= "\n\nThis message interrupted your command. The step is not done. Do what the message "
            . 'says, and then go on with the step. At the end, give your result with the tool StructuredOutput.';
    }
    $given{$uuid} = { key => $key, at => time, text => $text };
    print {$to_claude} $json->encode({ type => 'user', uuid => $uuid, parent_tool_use_id => undef,
        message => { role => 'user', content => [ { type => 'text', text => $text } ] } }) . "\n";
}

sub uuid {
    my @hex = map { sprintf '%02x', int rand 256 } 1 .. 16;
    $hex[6] = sprintf '%02x', (hex($hex[6]) & 0x0f) | 0x40;
    $hex[8] = sprintf '%02x', (hex($hex[8]) & 0x3f) | 0x80;
    return join '-', join('', @hex[0 .. 3]), join('', @hex[4, 5]), join('', @hex[6, 7]),
        join('', @hex[8, 9]), join('', @hex[10 .. 15]);
}

# Claude Code gave a message back, so the agent has it. A new turn starts with it.
sub got {
    my ($data) = @_;
    my $uuid = $data->{uuid} // '';
    my $message = $given{$uuid};
    if (!$message) {
        my $parts = ref $data->{message} eq 'HASH' ? $data->{message}{content} : undef;
        my $text = ref $parts eq 'ARRAY' ? join('', map { ref eq 'HASH' ? $_->{text} // '' : '' } @$parts)
            : $parts // '';
        ($message) = grep { !$_->{got} && $_->{text} eq $text } values %given;
    }
    return if !$message || $message->{got}++;
    return if $message->{key} eq 'prompt';
    $taken{ $message->{key} } = 1;
    ($result, $gave_at) = (undef, undef);
    system($^X, "$run/event.pl", 'got', $message->{key});
}

# The agent wrote a text, or gave a result, after it got these messages.
sub answered {
    for my $message (grep { $_->{got} && !$_->{answered} && $_->{key} ne 'prompt' } values %given) {
        $message->{answered} = 1;
        system($^X, "$run/event.pl", 'answered', $message->{key});
    }
}

# If Claude Code still must give a message back. After some seconds, Koba does not wait for it.
sub waits_for_proof {
    return scalar grep { !$_->{got} && $_->{key} ne 'prompt' && time - $_->{at} < $proof } values %given;
}

sub close_input {
    return unless $to_claude;
    close $to_claude;
    $to_claude = undef;
}

# Ends Claude Code and all processes below it: first with a request, and then without one.
sub end_all {
    my ($pid) = @_;
    my ($parents) = processes();
    my %children;
    push @{ $children{ $parents->{$_} } }, $_ for keys %$parents;
    my @tree = ($pid);
    for (my $i = 0; $i < @tree; $i++) { push @tree, @{ $children{ $tree[$i] } || [] } }
    my $status;
    # Claude Code ends by itself when its input is closed and nothing works.
    for (1 .. 20) {
        return $? if waitpid($pid, WNOHANG) == $pid;
        select(undef, undef, undef, 0.1);
    }
    kill 'TERM', @tree;
    for (1 .. 50) {
        $status = $? if !defined $status && waitpid($pid, WNOHANG) == $pid;
        last if defined $status && !grep { kill 0, $_ } @tree;
        select(undef, undef, undef, 0.1);
    }
    kill 'KILL', grep { kill 0, $_ } @tree;
    if (!defined $status) { waitpid($pid, 0); $status = $? }
    # The result is there, so the way that the program ended is not an error.
    return 0;
}

# Looks at the shell commands of the agent. `shell.sh` wrote the number of each one.
sub commands {
    my ($pid, $seconds, $known) = @_;
    opendir(my $folder, "$run/shells") or return;
    my @shells = grep { /\A[0-9]+\z/ } readdir $folder;
    closedir $folder;
    my ($parents, $used) = @shells ? processes() : return;
    return unless %$parents;
    my %children;
    push @{ $children{ $parents->{$_} } }, $_ for keys %$parents;

    for my $shell (@shells) {
        # It ended, and another program can have its number now.
        if (($parents->{$shell} // 0) != $pid) {
            unlink "$run/shells/$shell";
            delete $known->{$shell};
            next;
        }
        my @tree = ($shell);
        for (my $i = 0; $i < @tree; $i++) { push @tree, @{ $children{ $tree[$i] } || [] } }
        my %now = map { $_ => $used->{$_} } @tree;
        my $command = $known->{$shell} ||= { used => {%now}, worked => 0, quiet => 0 };
        my $before = $command->{used};
        $command->{worked} += $seconds;
        $command->{quiet}  += $seconds;
        if (keys %now != keys %$before
            || grep { !defined $before->{$_} || $now{$_} - $before->{$_} >= 1 } @tree)
        {
            @$command{qw(used quiet alone)} = (\%now, 0, 0);
        }

        if ($command->{quiet} >= $silent) {
            my $server = server(@tree);
            if ($server) { $command->{alone} = 0; next }
            # A busy computer can give a wrong answer, or a server did not open its port yet. So one look is not
            # enough, and Koba tells it before it ends the command.
            $command->{alone} = defined $server ? ($command->{alone} // 0) + 1 : 0;
            next if defined $server && $command->{alone} < 2;
            if (!$command->{silent}++) {
                slow('One command does nothing for ' . span($silent) . '.');
            }
            elsif ($command->{quiet} >= $dead && defined $server) {
                finish(@tree);
                slow('One command did nothing for ' . span($dead) . '. Koba ended it, and the step goes on.');
            }
            elsif ($command->{worked} >= $long && !$command->{long}++) {
                slow('One command works for ' . span($long) . '.');
            }
        }
        elsif ($command->{worked} >= $long && !$command->{long}++) {
            slow('One command works for ' . span($long) . '.') unless server(@tree);
        }
    }
}

# The parent and the seconds of processor time of each process.
sub processes {
    my (%parents, %used);
    for (`ps -axo pid=,ppid=,time=`) {
        my ($pid, $parent, $time) = split;
        my $days = $time =~ s/\A([0-9]+)-// ? $1 : 0;
        my $used = 0;
        $used = $used * 60 + $_ for split /:/, $time;
        ($parents{$pid}, $used{$pid}) = ($parent, $used + $days * 86_400);
    }
    return (\%parents, \%used);
}

# If one of these processes listens on a TCP port, or nothing when nobody can say it.
sub server {
    my $output = `lsof -nP -a -iTCP -sTCP:LISTEN -t -p @{[ join ',', @_ ]} 2> /dev/null`;
    return 1 if $output =~ /[0-9]/;
    return $? == -1 || $? >> 8 > 1 ? undef : 0;
}

# If one of these processes ended since the look at all processes, for example a server directly before the look at
# its port. Then the command goes on, and the next look sees it. Also when `ps` says nothing, Koba ends nothing.
sub moved {
    my ($now) = processes();
    return scalar grep { !exists $now->{$_} } @_;
}

# The shell first, so that the rest of its command does not run with a missing part.
sub finish {
    my @tree = @_;
    kill 'TERM', @tree;
    for (1 .. 20) {
        select(undef, undef, undef, 0.1);
        return unless grep { kill 0, $_ } @tree;
    }
    kill 'KILL', @tree;
}

sub slow {
    my ($text) = @_;
    show("\n$text\n");
    note('slow', $text);
}

sub span { return $_[0] >= 120 ? int($_[0] / 60) . ' minutes' : "$_[0] seconds" }

# If a command works in the background after the turn, or if its end started another turn.
sub works {
    open(my $in, '<:raw', "$run/events.jsonl") or return 0;
    my $works = 0;
    while (my $line = <$in>) {
        my $event = eval { $json->decode($line) } or next;
        my $name = $event->{event} // '';
        $works = $event->{background} ? 1 : 0 if $name eq 'Stop' && !$event->{agent};
        $works = 1 if $name eq 'UserPromptSubmit';
        $works = 0 if $name eq 'StopFailure' && !$event->{agent};
    }
    return $works;
}

# What the turn gives. No error and no handoff means that the agent forgot its result.
sub given {
    my ($status) = @_;
    if (!$result) {
        (my $text = substr($plain, -500)) =~ s/\A\s+|\s+\z//g;
        utf8::decode($text);
        $text = "Claude Code ended with the status $status and without a result. $text";
        return { error => 'ended', text => $text };
    }
    my %given = (
        text    => first($result->{result}, @{ $result->{errors} || [] }),
        cost    => $result->{total_cost_usd},
        seconds => int(($result->{duration_ms} // 0) / 1000),
    );
    my $usage = ref $result->{usage} eq 'HASH' ? $result->{usage} : {};
    $given{tokens} = {
        input  => ($usage->{input_tokens} // 0) + ($usage->{cache_creation_input_tokens} // 0)
            + ($usage->{cache_read_input_tokens} // 0),
        output => $usage->{output_tokens} // 0,
    } if %$usage;
    $given{limit} = $limit if $limit;
    if ($result->{is_error}) {
        $given{error}  = $error // 'session';
        $given{resets} = $resets if $resets;
    }
    elsif (ref $result->{structured_output} eq 'HASH') {
        $given{handoff} = $result->{structured_output};
        $given{text}    = first($given{handoff}{summary});
    }
    return \%given;
}

sub first { my ($text) = grep { defined && !ref && length } @_; return $text // '' }

sub line {
    my ($line) = @_;
    my $data = $line =~ /^\{/ && result_of_tool($line) ? eval { $json->decode($line) } : undef;
    if ($line !~ /^\{/) {
        $plain = substr("$plain$line\n", -4000);
        utf8::decode($line);
        return show("$line\n");
    }
    return unless ref $data eq 'HASH';
    my ($type, $sub) = map { $_ // '' } @$data{qw(type subtype)};

    says_model($data->{model}) if $type eq 'system' && $sub eq 'init';
    says_pays($data->{apiKeySource}) if $type eq 'system' && $sub eq 'init';
    if ($type eq 'result') {
        # Koba asked for this interruption, so its error is not an error of the step.
        if ($data->{is_error} && $interrupted) { $interrupted = 0; return }
        $result = $data;
        answered();
        if (!$data->{is_error} && ref $data->{structured_output} eq 'HASH') {
            ($valid, $gave_at) = ($data, time);
            show("\nThe agent gave its result. Koba ends its commands.\n");
            note('gave', 'The agent gave its result. Koba ends its commands.');
        }
    }
    elsif ($type eq 'rate_limit_event') {
        my $info = $data->{rate_limit_info} || {};
        $resets = ($info->{status} // '') eq 'rejected' && ($info->{resetsAt} // '') =~ /\A(\d+)/
            ? $1 + 0 : undef;
        # What the subscription says about its limit, for the page of the subscriptions. No secret is in it.
        $limit = { map { $_ => $info->{$_} }
            grep { defined $info->{$_} && !ref $info->{$_} }
            qw(status rateLimitType resetsAt utilization overageStatus isUsingOverage) };
    }
    elsif ($type eq 'system' && $sub eq 'api_retry') {
        my $text = sprintf 'Claude does not answer (%s). Try %s of %s.',
            map { $_ // '?' } @$data{qw(error attempt max_retries)};
        show("$text\n");
        note('retry', $text);
    }
    elsif ($type eq 'assistant' || $type eq 'user') { message($data, $type) }
}

# The result of a tool can be a full file, and only an error of it goes to the terminal.
sub result_of_tool {
    return $_[0] !~ /^\{"type":"user"/ || $_[0] =~ /"is_error":\s*true/ || $_[0] =~ /"isReplay":\s*true/;
}

sub message {
    my ($data, $type) = @_;
    return got($data) if $type eq 'user' && $data->{isReplay};
    my $inside = $data->{parent_tool_use_id};
    $error = $data->{error} if $data->{error} && !$inside;
    says_model($data->{message}{model})
        if $type eq 'assistant' && !$inside && ref $data->{message} eq 'HASH';
    my $parts = ref $data->{message} eq 'HASH' ? $data->{message}{content} : undef;
    for my $part (ref $parts eq 'ARRAY' ? grep { ref eq 'HASH' } @$parts : ()) {
        my $kind = $part->{type} // '';
        if ($type eq 'assistant' && $kind eq 'text' && !$inside && !$data->{error}) {
            my $text = first($part->{text});
            next unless $text =~ /\S/;
            show("\n$text\n");
            note('say', $text);
            answered();
        }
        elsif ($kind eq 'tool_use') {
            $worked = 1;
            next if ($part->{name} // '') eq 'StructuredOutput';
            my $input = ref $part->{input} eq 'HASH' ? $part->{input} : {};
            my $target = first(@$input{qw(command file_path pattern url query description)});
            one($inside ? '    ' : '', "\x{2192} $part->{name} $target");
        }
        elsif ($kind eq 'tool_result' && $part->{is_error}) {
            my $content = $part->{content};
            $content = join ' ', map { ref eq 'HASH' ? $_->{text} // '' : '' } @$content
                if ref $content eq 'ARRAY';
            one('  ', "\x{2717} " . ($content // ''));
        }
    }
}

# An error of Claude Code itself has the name <synthetic>.
sub says_model {
    my ($name) = @_;
    return if !defined $name || ref $name || $name eq $said || $name !~ m{\A[\w.:/\@\[\]-]{1,200}\z}a;
    note('model', $said = $name);
}

# What pays for the session: "none" is a subscription, and each other source is an API key. It is
# only the name of the source, and never a key.
sub says_pays {
    my ($source) = @_;
    return if !defined $source || ref $source || $source eq $pays || $source !~ m{\A[\w .:/-]{1,80}\z}a;
    note('pays', $pays = $source);
}

sub one {
    my ($before, $text) = @_;
    $text =~ s/\s+/ /g;
    show($before . substr($text, 0, 300) . "\n");
}

sub farewell {
    my $handoff = $result->{structured_output};
    show("\nResult: " . first($handoff->{result}) . '. ' . first($handoff->{summary}) . "\n");
    for my $decision (ref $handoff->{decisions} eq 'ARRAY' ? @{ $handoff->{decisions} } : ()) {
        show('Decision: ' . first($decision->{text}) . "\n") if ref $decision eq 'HASH';
    }
    my $seconds = int(($result->{duration_ms} // 0) / 1000);
    show(sprintf "%d min %02d s, %.2f dollars\n", $seconds / 60, $seconds % 60,
        $result->{total_cost_usd} // 0);
    show("To continue this conversation: claude --resume $id\n");
}

# Claude Code does not ask for the trust with --print, but only the owner can give it.
sub trusted {
    my $file = ($ENV{CLAUDE_CONFIG_DIR} // $ENV{HOME} // '') . '/.claude.json';
    open(my $in, '<:raw', $file) or return 0;
    my $data = eval { local $/; $json->decode(<$in>) };
    my $projects = ref $data eq 'HASH' ? $data->{projects} : undef;
    return 0 unless ref $projects eq 'HASH';
    for my $at (getcwd(), $clone) {
        utf8::decode($at);
        while (1) {
            my $project = $projects->{$at};
            return 1 if ref $project eq 'HASH' && $project->{hasTrustDialogAccepted};
            last if $at eq dirname($at);
            $at = dirname($at);
        }
    }
    return 0;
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
