#!/usr/bin/perl
# Koba as a built release on the computer of its owner. See docs/specs/k51-fast-restart.md and docs/local.md.
use strict;
use warnings;

use Fcntl qw(:flock :mode O_WRONLY O_CREAT O_EXCL);
use File::Basename qw(basename dirname);
use File::Path qw(make_path remove_tree);
use HTTP::Tiny;
use IO::Handle;
use IO::Socket::INET;
use JSON::PP ();
use POSIX qw(strftime WNOHANG);
use Time::HiRes qw(sleep time);

my $usage = <<'END';
Usage:
  mise run local:check                      shows what a restart can interrupt, without a build
  mise run local:update [VERSION] [--safe|--yes]   builds a release and changes to it
  mise run local:start                      starts Koba, and keeps it in work. Ctrl-C ends it
  mise run local:restart [--yes]            starts the same version again
  mise run local:back [--yes]               goes to the version before
  mise run local:status                     shows the versions

  For a release of the queue (docs/specs/k86-release-in-the-queue.md), without a question:
  perl scripts/local.pl build COMMIT        only builds this commit of this checkout
  perl scripts/local.pl switch COMMIT       changes to its build, and never builds. Status 10: it cannot change
                                            now. 11: the build is missing. Both changed nothing
  perl scripts/local.pl running             prints only the number of the version that answers

  For the action `update` of Koba (docs/specs/k87-pause-and-update.md):
  perl scripts/local.pl update [VERSION] --release [--safe|--yes]   takes only a release that is not older
  perl scripts/local.pl update-state        prints the state of the last update as one line of JSON

VERSION is a release such as v0.29.0, or a commit. --yes agrees to the end of the work that the command shows.
--safe requires a running release. It refuses to interrupt known work. It cannot be combined with --yes.
The folder is ~/.koba/local, or the value of KOBA_LOCAL.
END

umask 077;
STDOUT->autoflush(1);
binmode STDERR, ':utf8';
binmode STDOUT, ':utf8';

my $checkout = dirname(dirname(do { require Cwd; Cwd::abs_path($0) }));
my $folder = $ENV{KOBA_LOCAL} || "$ENV{HOME}/.koba/local";
# Seconds. The tests use shorter ones.
my %wait = (stop => 10, programs => 3, answer => 60, stay => 5, pause => 2, count => 600);
if (my $own = $ENV{KOBA_LOCAL_WAIT}) { %wait = (%wait, map { split /=/ } split /,/, $own) }

my $json = JSON::PP->new->canonical->utf8;
my %lock;

sub say_ { print "@_\n" }
# The update that works now: the version before, and the wanted one. See docs/specs/k87-pause-and-update.md.
my %updating;

sub fail {
    my $text = $_[0];
    # Only the process with the lock writes the state of an update.
    if (%updating) { my %was = %updating; %updating = (); update_state('failed', %was, reason => $text) }
    print STDERR "koba: $text\n";
    exit 1;
}

## Files

sub path { join '/', $folder, @_ }

sub slurp {
    open(my $file, '<', $_[0]) or return undef;
    local $/;
    my $text = <$file>;
    return $text;
}

# A stop in the middle leaves the old file.
sub put {
    my ($name, $text) = @_;
    my $new = path("$name.new");
    unlink $new;
    sysopen(my $file, $new, O_WRONLY | O_CREAT | O_EXCL, 0600) or fail("could not write $new: $!");
    print $file $text or fail("could not write $new: $!");
    close $file or fail("could not write $new: $!");
    rename $new, path($name) or fail("could not write " . path($name) . ": $!");
}

# Perl closes these files in each program that it starts, so only this process has the lock.
sub lock_ {
    my ($name, $how) = @_;
    open($lock{$name}, '>>', path("$name.lock")) or fail("could not open the lock $name: $!");
    return flock($lock{$name}, $how);
}
sub unlock { close delete $lock{$_[0]} }

sub keeper {
    my $free = lock_('keeper', LOCK_SH | LOCK_NB);
    unlock('keeper');
    return !$free;
}

sub current { my $name = slurp(path('current')); chomp $name if defined $name; return $name }
sub history { my $text = slurp(path('history')); return $text ? @{ $json->decode($text) } : () }
sub history_put { put('history', $json->encode([@_])) }
sub koba_pid { my $pid = slurp(path('koba.pid')); return $pid && $pid =~ /\A(\d+)/ ? $1 : undef }

## Settings

sub prepare {
    make_path(map { path($_) } '', qw(versions backups tmp));
    chmod 0700, $folder, path('backups');
    my $file = path('settings');
    if (-e $file) {
        my @stat = stat $file;
        fail("$file must be a file that only you can use. Use: chmod 600 $file")
            if $stat[4] != $< || $stat[2] & 077;
        return;
    }

    my $main = output('git', '-C', $checkout, 'rev-parse', '--path-format=absolute', '--git-common-dir');
    my %first = (KOBA_WORKSPACE => dirname(dirname($main)));
    my @left;
    for my $name (sort keys %ENV) {
        next unless $name =~ /\A(?:KOBA_|LINEAR_|OP_ACCOUNT\z|OSHABERI_|GITHUB_TOKEN\z|GH_TOKEN\z)/;
        next if $name =~ /\AKOBA_(?:LOCAL|TEST|SERVER|PORT|WAIT)/ || $ENV{$name} eq '';
        if ($name =~ /KEY|TOKEN|SECRET|PASSWORD|DATABASE|CONFIG_JSON/ && $ENV{$name} !~ m{\Aop://}) {
            push @left, $name;
        }
        else { $first{$name} = $ENV{$name} }
    }
    open(my $random, '<:raw', '/dev/urandom') or fail("no random numbers: $!");
    read($random, my $bytes, 48) == 48 or fail('no random numbers');
    $first{SECRET_KEY_BASE} = unpack 'H*', $bytes;

    put('settings', join '', "# The settings of Koba. Each line is NAME=value, without quotes. Keep this file private.\n",
        map { "$_=$first{$_}\n" } sort keys %first);
    say_("The settings are in $file.");
    say_("These keys are not in it: @left. Koba gets them from the terminal of `mise run local:start`.") if @left;
}

my (%settings, $token);
sub settings {
    return if %settings;
    my $text = slurp(path('settings')) // fail('there are no settings. Use: mise run local:update');
    for (split /\n/, $text) {
        next if /\A\s*(?:#|\z)/;
        /\A([A-Z][A-Z0-9_]*)=(.*)\z/ or fail('a line of ' . path('settings') . ' is not NAME=value');
        $settings{$1} = $2;
    }
    $settings{OSHABERI_API_TOKEN} = $token if defined $token;
}

sub setting { settings(); return $settings{$_[0]} // $ENV{$_[0]} }
# The port of a terminal is often the one of another program, so only the file counts.
sub port { settings(); return $settings{PORT} // 4150 }

sub database {
    my $url = setting('KOBA_DATABASE_URL') // return 'koba_dev';
    return $url =~ m{/(\w+)(?:\?[^/]*)?\z} ? $1 : fail('KOBA_DATABASE_URL has no database with a simple name');
}

# What a release gets. Another Erlang or Elixir of the terminal must not change it.
sub environment {
    my ($name) = @_;
    settings();
    delete @ENV{ grep { /\A(?:RELEASE_|MIX_|ERL_|ELIXIR_|BINDIR\z|ROOTDIR\z|EMU\z|PROGNAME\z)/ } keys %ENV };
    @ENV{keys %settings} = values %settings;
    # A value that the keeper could not get must be missing, and not empty.
    delete @ENV{ grep { $settings{$_} eq '' } keys %settings };
    $ENV{LANG} = 'en_US.UTF-8' unless ($ENV{LC_ALL} || $ENV{LANG} || '') =~ /utf-?8/i;
    $ENV{PORT} = port();
    $ENV{KOBA_RELEASE} = $name;
    $ENV{RELEASE_DISTRIBUTION} = 'none';
    $ENV{RELEASE_TMP} = path('tmp');
    # A dump of a crash would have the keys.
    $ENV{ERL_CRASH_DUMP_SECONDS} = $ENV{ERL_CRASH_DUMP_BYTES} = 0;
}

## Programs

sub run { return system({ $_[0] } @_) == 0 }

sub output {
    open(my $pipe, '-|', @_) or fail("could not start $_[0]: $!");
    local $/;
    my $text = <$pipe> // '';
    close $pipe or fail("this command failed: @_");
    # chomp does nothing here, because $/ has no value.
    $text =~ s/\n\z//;
    return $text;
}

# Runs a program in the container of the database, with files for its input and its output.
sub in_database {
    my ($in, $out, @command) = @_;
    my $pid = fork() // fail("no process: $!");
    if (!$pid) {
        open(STDIN, '<', $in // '/dev/null') or POSIX::_exit(126);
        if (defined $out) { open(STDOUT, '>', $out) or POSIX::_exit(126) }
        exec('docker', 'compose', '-f', "$checkout/compose.yaml", 'exec', '-T', 'postgres', @command)
            or POSIX::_exit(127);
    }
    waitpid($pid, 0);
    return $? == 0;
}

sub sql {
    my ($database, @lines) = @_;
    my $out = path('tmp', "sql.$$");
    my $good = in_database(undef, $out, 'psql', '-qXAt', '-U', 'postgres', '-d', $database,
        '-v', 'ON_ERROR_STOP=1', '-1', map { ('-c', $_) } @lines);
    my $text = slurp($out) // '';
    unlink $out;
    chomp $text;
    return $good ? $text : undef;
}

sub release {
    my ($name, $function) = @_;
    my $program = path('versions', $name, 'bin/koba');
    my $pid = open(my $pipe, '-|') // fail("no process: $!");
    if (!$pid) {
        environment($name);
        delete $ENV{OSHABERI_API_TOKEN};
        exec($program, 'eval', $function) or POSIX::_exit(127);
    }
    local $/;
    my $text = <$pipe> // '';
    return (close($pipe) ? 1 : 0, $text);
}

# What a start of this version changes, and what a restart ends. It changes nothing.
sub look {
    my ($name) = @_;
    my ($good, $text) = release($name, 'Koba.Release.look');
    my ($line) = $text =~ /^KOBA-LOOK (.*)$/m;
    return $good && $line ? $json->decode($line) : undef;
}

## The database

sub database_there {
    my $name = database();
    my $there = sql('postgres', "SELECT count(*) FROM pg_database WHERE datname = '$name'")
        // fail('the database gives no answer. Use: mise run db:start');
    return if $there;
    in_database(undef, undef, 'createdb', '-U', 'postgres', $name) or fail("could not make the database $name");
    say_("Koba has a new database, $name.");
}

# The container must have the database that Koba uses. If not, the backup would have other data.
sub same_database {
    my ($look) = @_;
    my $address = output('docker', 'compose', '-f', "$checkout/compose.yaml", 'port', 'postgres', '5432');
    my ($port) = $address =~ /:(\d+)\z/;
    return $look->{database} eq database() && $look->{host} =~ /\A(?:localhost|127\.0\.0\.1)\z/
        && $port && $look->{port} == $port;
}

sub stamp { return strftime('%Y%m%dT%H%M%SZ', gmtime) }

# Gives the path, or nothing. Koba is stopped now, so the backup has all data.
sub backup {
    my ($look, $version) = @_;
    if (!same_database($look)) {
        print STDERR "koba: the database of Koba is not the one of compose.yaml, so this command cannot save it.\n";
        return;
    }
    my $file = path('backups', database() . '-' . stamp() . "-$version.dump");
    my $list = path('tmp', "list.$$");
    my $good = in_database(undef, "$file.new", 'pg_dump', '-U', 'postgres', '-Fc', database())
        && in_database("$file.new", $list, 'pg_restore', '--list')
        && (slurp($list) // '') =~ /TABLE DATA public schema_migrations/;
    unlink $list;
    if (!$good || !rename "$file.new", $file) { unlink "$file.new"; return }
    say_("The backup of the database is $file");
    return $file;
}

# The backup goes into a new database. Then the names change in one step, and the present data stays.
sub restore {
    my ($file) = @_;
    my ($name, $stamp) = (database(), lc stamp());
    my ($new, $old) = ("${name}_new_$stamp", "${name}_before_$stamp");
    my $good = in_database(undef, undef, 'createdb', '-U', 'postgres', $new)
        && in_database($file, undef, 'pg_restore', '-U', 'postgres', '--exit-on-error', '-d', $new)
        && defined sql('postgres', qq(ALTER DATABASE "$name" RENAME TO "$old"),
            qq(ALTER DATABASE "$new" RENAME TO "$name"));
    if (!$good) { in_database(undef, undef, 'dropdb', '-U', 'postgres', '--if-exists', $new); return 0 }
    say_("The present data stays in the database $old.");
    return 1;
}

## Start and stop of Koba

# With a time limit, Perl on macOS gives a socket also when no program listens.
sub listens { return IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => port()) }

# These end with Koba, and need a moment for it.
sub programs {
    my ($pid) = @_;
    return map { /\A\s*(\d+)\s+$pid\s+\S*perl\b.*\brun\.pl\b/ ? $1 : () } `ps -axo pid=,ppid=,command=`;
}

sub gone {
    my ($seconds, @pids) = @_;
    my $end = time + $seconds;
    while (grep { kill 0, $_ } @pids) { return 0 if time > $end; sleep 0.02 }
    return 1;
}

# The keeper takes the status of its child, so it gives its own look for the end.
sub end_koba {
    my ($pid, $gone) = @_;
    $gone //= sub { gone($_[0], $pid) };
    my @programs = programs($pid);
    kill 'TERM', $pid;
    if (!$gone->($wait{stop})) { kill 'KILL', $pid; $gone->(5) }
    gone($wait{programs}, @programs);
}

# The keeper sees the new text, so it knows that a change stopped Koba.
sub hold {
    lock_('change', LOCK_EX) or fail("could not get the lock: $!");
    put('change', time . "-$$\n");
    my $pid = koba_pid();
    end_koba($pid) if $pid;
    # The next one that is there is from the new start.
    unlink path('koba.pid');
}

sub answers {
    my ($name) = @_;
    my $answer = HTTP::Tiny->new(timeout => 5, no_proxy => ['127.0.0.1'])->get('http://127.0.0.1:' . port() . '/');
    return $answer->{success} && $answer->{content} =~ /id="koba-version".*?Koba \Q$name\E\s*</s;
}

# Gives the time of the first answer when this version works, and nothing when it ended or gave no answer.
sub good {
    my ($name) = @_;
    my $end = time + $wait{answer};
    my $first;
    while (time < $end) {
        my $pid = koba_pid();
        return if $first && (!$pid || $pid != $first);
        $first //= $pid;
        if ($first && answers($name)) {
            my $at = time;
            sleep $wait{stay};
            my $now = koba_pid();
            return $now && $now == $first && answers($name) ? $at : undef;
        }
        sleep 0.05;
    }
    return;
}

sub stay_stopped {
    my ($why) = @_;
    put('stopped', "$why\n");
    unlock('change');
    fail("$why\nKoba is stopped. To go to the version before with its data, use: mise run local:back");
}

## Commands

sub agree {
    my ($yes, $question) = @_;
    return if $yes;
    fail('this needs a yes. Use the command again with --yes. Nothing changed.') unless -t STDIN && -t STDOUT;
    print "$question (yes or no) ";
    my $answer = <STDIN> // '';
    fail('nothing changed.') unless $answer =~ /\Ay(?:es)?\s*\z/i;
}

sub show_work {
    my ($look) = @_;
    my @work = @{ $look->{work} };
    say_('Agents in Rex go on, and Koba finds them again after the restart.');
    say_(@work ? 'The restart ends this work:' : 'The restart ends no work.');
    say_("  - $_") for @work;
    return scalar @work;
}

# A previous release can omit the Rex count. It must still know the work at risk.
sub checked_look {
    my ($name) = @_;
    my $look = eval { look($name) };
    fail("Koba $name cannot report the restart risk. Nothing changed.")
        unless ref($look) eq 'HASH' && ref($look->{work}) eq 'ARRAY'
            && ref($look->{new}) eq 'ARRAY' && ref($look->{unknown}) eq 'ARRAY'
            && defined $look->{flow} && $look->{flow} =~ /\A\d+\z/;
    return $look;
}

sub check {
    my $name = current() // fail('There is no installed release. Nothing changed.');
    my $pid = koba_pid();
    fail('The installed release does not answer. Nothing changed.')
        unless $pid && answers($name);
    my $look = checked_look($name);
    fail('The database does not match the running release. Nothing changed.')
        if @{ $look->{new} } || @{ $look->{unknown} };
    fail('The release changed during the check. Check again.')
        unless (current() // '') eq $name && (koba_pid() // 0) == $pid && answers($name);
    say_("Koba $name answers now. This check does not reserve a restart.");
    say_('Open runs in Rex: ' . ($look->{rex} // 'unknown'));
    say_("Durable headless runs: $look->{flow}");
    fail('A restart can interrupt work. Wait and check again.') if show_work($look);
}

sub one_at_a_time {
    fail('Koba is not here yet. Use: mise run local:update') unless -d $folder;
    lock_('command', LOCK_EX | LOCK_NB) or fail('another update or way back works now');
}

sub commit {
    my ($source, $wanted) = @_;
    if (!defined $wanted) {
        ($wanted) = grep { /\Av\d+\.\d+\.\d+\z/ }
            split /\n/, output('git', '-C', $source, 'tag', '--list', 'v*', '--sort=-v:refname');
        fail('there is no release yet') unless $wanted;
    }
    fail('this is not a version') unless $wanted =~ /\A[0-9A-Za-z][0-9A-Za-z._\/-]*\z/;
    for my $name ("refs/tags/$wanted", "refs/tags/v$wanted", "refs/remotes/origin/$wanted", $wanted) {
        open(my $pipe, '-|', 'git', '-C', $source, 'rev-parse', '--verify', '--quiet', "$name^{commit}") or next;
        my $id = <$pipe>;
        if (close($pipe) && $id) { chomp $id; return $id }
    }
    fail("there is no version $wanted");
}

# The folder with the code, and the address of the server.
sub source {
    my $source = path('source');
    my $origin = $ENV{KOBA_LOCAL_SOURCE} || output('git', '-C', $checkout, 'remote', 'get-url', 'origin');
    if (!-d "$source/.git") {
        run('git', 'clone', '--quiet', '--no-checkout', $origin, $source) or fail('could not get the code of Koba');
    }
    return ($source, $origin);
}

# The name of the build of a commit. Another folder can have the same commit, so it is not from the folder.
sub name_of {
    my ($repository, $id) = @_;
    my $mix = output('git', '-C', $repository, 'show', "$id:mix.exs");
    my ($version) = $mix =~ /version: "([0-9A-Za-z.+-]+)"/ or fail('this commit has no version of Koba');
    return "$version-" . substr($id, 0, 7);
}

sub build {
    my ($wanted) = @_;
    my ($source, $origin) = source();
    run('git', '-C', $source, 'remote', 'set-url', 'origin', $origin)
        && run('git', '-C', $source, 'fetch', '--quiet', '--tags', '--force', '--prune', 'origin')
        or fail('could not get the newest code of Koba. Nothing changed.');
    return build_commit($source, commit($source, $wanted));
}

sub build_commit {
    my ($source, $id) = @_;
    my $name = name_of($source, $id);
    return $name if -d path('versions', $name);

    say_("Building Koba $name. The present Koba goes on.");
    # The old files of the assets would stay in the release.
    run('git', '-C', $source, 'checkout', '--quiet', '--force', '--detach', $id)
        && run('git', '-C', $source, 'clean', '-fdxq', 'priv')
        or fail('could not get the files of this version. Nothing changed.');
    my $new = path('versions', '.build');
    remove_tree($new);
    my $start = time;
    {
        local %ENV = (%ENV, MIX_ENV => 'local', MISE_TRUSTED_CONFIG_PATHS => $source);
        for my $command (
            [qw(mise install --quiet erlang elixir)],
            [qw(mise exec -- mix local.hex --force --if-missing)],
            [qw(mise exec -- mix local.rebar --force --if-missing)],
            [qw(mise exec -- mix deps.get --only local --check-locked)],
            [qw(mise exec -- mix assets.setup)],
            [qw(mise exec -- mix compile)],
            [qw(mise exec -- mix assets.deploy)],
            [qw(mise exec -- mix release --overwrite --path), $new])
        {
            my $pid = fork() // fail("no process: $!");
            if (!$pid) {
                chdir $source or POSIX::_exit(126);
                exec('nice', '-n', '10', @$command) or POSIX::_exit(127);
            }
            waitpid($pid, 0);
            fail("the build failed at: @$command[grep { $_ < 6 } 0 .. $#$command]. Nothing changed.") if $?;
        }
    }
    fail('the build gave no program. Nothing changed.') unless -x "$new/bin/koba";
    rename $new, path('versions', $name) or fail("could not keep the build: $!");
    say_(sprintf 'The build is ready after %d seconds.', time - $start);
    return $name;
}

# Only versions that no command can use now go away.
sub clean {
    my %keep = map { $_ => 1 } grep { defined } current(), map { $_->{version} } history();
    my @others = sort { -M $a <=> -M $b } grep { !$keep{ basename($_) } } glob(path('versions', '*'));
    shift @others;
    remove_tree($_) for @others;
}

sub remember {
    my ($version, $backup) = @_;
    my @history = history();
    unshift @history, { version => $version, backup => $backup, at => strftime('%Y-%m-%d %H:%M:%S', localtime) };
    splice @history, 2 if @history > 2;
    history_put(@history);
}

sub change {
    my ($name, $look) = @_;
    my $old = current();
    my @before = history();
    my $new = @{ $look->{new} };
    my $start = time;
    hold();
    my $file;
    if ($new) {
        $file = backup($look, $old);
        if (!$file) { unlock('change'); fail("no backup, so no migration. Koba $old starts again.") }
        my ($good) = release($name, 'Koba.Release.migrate');
        if (!$good) {
            my $after = look($name);
            if ($after && @{ $after->{new} } == $new) {
                unlock('change');
                fail("the migration failed, and it changed nothing. Koba $old starts again.");
            }
            remember($old, $file);
            put('current', "$name\n");
            stay_stopped('the migration failed after a part of its work.');
        }
    }
    remember($old, $file) if $name ne $old;
    put('current', "$name\n");
    unlink path('stopped');
    unlock('change');

    my $at = good($name);
    if (!$at && $new) { hold(); stay_stopped("Koba $name gives no good answer, and its migration ran.") }
    if (!$at) {
        fail("Koba $name gives no good answer. Look at the terminal of `mise run local:start`.") if $name eq $old;
        hold();
        put('current', "$old\n");
        history_put(@before);
        unlock('change');
        my $again = good($old) ? 'works again' : 'also gives no answer';
        fail("Koba $name gives no good answer. Koba $old $again. Look at the terminal of `mise run local:start`.");
    }
    say_(sprintf 'Koba %s works. The time without an answer was %.1f seconds.', $name, $at - $start);
}

# The state of an update as a file, so that the new Koba can read it: building, changing, done, or failed.
sub update_state {
    my ($state, %more) = @_;
    return unless -d $folder;
    put('update.json', $json->encode({ state => $state, at => time, %more }) . "\n");
}

# Prints the state of the last update as one line of JSON. An update that says that it works, but has no
# lock, failed.
sub update_json {
    my $text = -d $folder ? slurp(path('update.json')) : undef;
    my $state = $text ? eval { $json->decode($text) } : undef;
    $state = { state => 'none' } unless ref $state eq 'HASH';
    if (($state->{state} // '') =~ /\A(?:building|changing)\z/ && lock_('command', LOCK_SH | LOCK_NB)) {
        unlock('command');
        $state = { %$state, state => 'failed', reason => 'The update ended without a result.' };
    }
    else { unlock('command') if $lock{command} }
    $state->{current} = -d $folder ? current() : undef;
    $state->{works} = (-d $folder && keeper() && koba_pid()) ? JSON::PP::true : JSON::PP::false;
    say_($json->encode($state));
}

# Only a release, and not one that is older than the version that works now.
sub only_release {
    my ($wanted) = @_;
    return unless defined $wanted;
    fail('this is not a release. A release has a name such as v0.33.0. Nothing changed.')
        unless $wanted =~ /\Av(\d+)\.(\d+)\.(\d+)\z/;
    my @new = ($1, $2, $3);
    my $now = -d $folder ? current() : undef;
    return unless defined $now && $now =~ /\A(\d+)\.(\d+)\.(\d+)/;
    my @old = ($1, $2, $3);
    for my $i (0 .. 2) {
        return if $new[$i] > $old[$i];
        fail("the release $wanted is older than Koba $now. To go back, use: mise run local:back. Nothing changed.")
            if $new[$i] < $old[$i];
    }
}

sub update {
    my ($yes, $safe, $wanted, $release) = @_;
    only_release($wanted) if $release;
    check() if $safe;
    prepare();
    one_at_a_time();
    settings();
    %updating = (before => current(), wanted => $wanted);
    update_state('building', %updating);
    my $name = build($wanted);
    $updating{wanted} = $name;
    my $old = current();
    database_there();
    my $look = $safe ? checked_look($name) : look($name);
    fail("Koba $name cannot read the database. Nothing changed.") unless $look;
    fail("the database is newer than Koba $name. To go back with its data, use: mise run local:back") if @{ $look->{unknown} };

    if (!keeper()) {
        fail('The keeper stopped. The release did not change.') if $safe;
        remember($old, undef) if defined $old && $old ne $name;
        put('current', "$name\n");
        clean();
        say_("Koba $name is ready. It does not work yet. Stop the other Koba, and use: mise run local:start");
        update_state('done', %updating);
        %updating = ();
        return;
    }
    if (defined $old && $name eq $old && koba_pid()) {
        say_("Koba $name works already.");
        update_state('done', %updating);
        %updating = ();
        return;
    }
    say_(@{ $look->{new} } ? 'New migrations: ' . join(', ', @{ $look->{new} }) : 'There are no new migrations.');
    if (show_work($look)) {
        fail('A restart can interrupt work. The release did not change.') if $safe;
        agree($yes, "Change to Koba $name now?");
    }
    check() if $safe;
    update_state('changing', %updating);
    change($name, $look);
    update_state('done', %updating);
    %updating = ();
    clean();
}

## A release of the queue. These commands ask nothing.

# The commit is not on the server yet, so it comes from this checkout.
sub build_here {
    my $id = commit($checkout, $_[0]);
    prepare();
    one_at_a_time();
    my ($source) = source();
    run('git', '-C', $source, 'fetch', '--quiet', '--no-tags', $checkout, $id)
        or fail('could not get this commit. Nothing changed.');
    my $name = build_commit($source, $id);
    say_("Koba $name is ready. The present Koba goes on.");
}

# Nothing changed, and a later try can be good.
sub not_now { say_("$_[0] Nothing changed."); exit 10 }

sub switch {
    fail('Koba is not here yet. Use: mise run local:update') unless -d $folder;
    lock_('command', LOCK_EX | LOCK_NB) or not_now('Another update or way back works now.');
    my $name = name_of($checkout, commit($checkout, $_[0]));
    if (!-x path('versions', $name, 'bin/koba')) { say_("There is no build of Koba $name. Nothing changed."); exit 11 }
    my $old = current();
    fail('Koba does not work, so nothing can answer after a change. Use: mise run local:start')
        unless defined $old && keeper();
    if ($name eq $old && koba_pid() && answers($name)) { say_("Koba $name works already."); return }
    my $look = checked_look($name);
    fail("the database is newer than Koba $name. Nothing changed.") if @{ $look->{unknown} };
    not_now('This work is not done yet.') if show_work($look);
    # The way back would refuse then. See decision 9 of K51.
    not_now("$look->{flow} headless steps go on without Koba, and this version changes the database.")
        if @{ $look->{new} } && $look->{flow};
    change($name, $look);
    clean();
}

# The number without the commit.
sub running {
    my $name = -d $folder ? current() : undef;
    fail('no version answers') unless defined $name && koba_pid() && answers($name);
    say_($name =~ s/-[0-9a-f]{7}\z//r);
}

sub restart {
    my ($yes) = @_;
    one_at_a_time();
    my $name = current();
    fail('Koba does not work. Use: mise run local:start') unless defined $name && keeper();
    my $look = look($name) // fail('Koba cannot read the database. Nothing changed.');
    fail('the database is newer than this Koba. Nothing changed.') if @{ $look->{unknown} };
    agree($yes, 'Restart Koba now?') if show_work($look);
    change($name, $look);
}

sub back {
    my ($yes) = @_;
    one_at_a_time();
    my ($to, @rest) = history();
    fail('there is no version before') unless $to;
    my ($now, $name) = (current(), $to->{version});
    fail("the files of Koba $name are not there") unless -x path('versions', $name, 'bin/koba');
    my $look = look($name) // fail("Koba $name cannot read the database. Nothing changed.");
    my $restore = @{ $look->{unknown} } > 0;
    if ($restore) {
        fail("the database is newer than Koba $name, and there is no backup for it. Nothing changed.")
            unless $to->{backup} && -s $to->{backup};
        # An unknown number is not zero.
        fail("Koba $name cannot count the headless steps. Nothing changed.")
            unless defined $look->{flow} && $look->{flow} =~ /\A\d+\z/;
        # The version before does not know these steps, and would start them a second time.
        fail("$look->{flow} headless steps go on without Koba. Stop their runs first. Nothing changed.") if $look->{flow};
        say_("The database goes back to $to->{at}. Koba $name does not have what changed after this time.");
        say_("The backup is $to->{backup}");
    }
    show_work($look) if koba_pid();
    agree($yes, "Go back to Koba $name now?");

    my $keeper = keeper();
    fail('another program uses the port ' . port() . '. Stop it first. Nothing changed.') if !$keeper && listens();
    my $start = time;
    hold() if $keeper;
    if ($restore && !(backup($look, $now) && restore($to->{backup}))) {
        unlock('change') if $keeper;
        fail("the way back failed, and the data did not change.");
    }
    put('current', "$name\n");
    history_put(@rest);
    unlink path('stopped');
    if (!$keeper) { say_("Koba $name is ready. Use: mise run local:start"); return }
    unlock('change');
    my $at = good($name) // fail("Koba $name gives no good answer. Look at the terminal of `mise run local:start`.");
    say_(sprintf 'Koba %s works. The time without an answer was %.1f seconds.', $name, $at - $start);
}

sub status {
    my $name = current() // fail('Koba is not here yet. Use: mise run local:update');
    my $pid = keeper() && koba_pid();
    say_("Koba $name " . ($pid ? 'works on http://127.0.0.1:' . port() : 'does not work now'));
    say_("Before it: $_->{version}, until $_->{at}" . ($_->{backup} ? ", with the backup $_->{backup}" : '')) for history();
    say_("The folder is $folder");
}

# 1Password asks one time, also for all later updates. Only the environment of Koba gets the value.
sub token {
    my $reference = setting('OSHABERI_API_TOKEN') // return;
    return unless $reference =~ m{\Aop://};
    $token = '';
    say_('Approve the request of 1Password, so that Koba can publish to Discord.');
    local $ENV{OP_ACCOUNT} = setting('OP_ACCOUNT') // '';
    delete $ENV{OP_ACCOUNT} if $ENV{OP_ACCOUNT} eq '';
    if (open(my $pipe, '-|', 'op', 'read', $reference)) {
        my $value = <$pipe> // '';
        chomp $value;
        $token = $value if close($pipe);
    }
    print STDERR "Koba starts without the token of Oshaberi, so it cannot publish.\n" if $token eq '';
    # Each start of Koba reads the settings again, and then puts this value in.
    %settings = ();
}

sub start {
    my $name = current() // fail('Koba is not here yet. Use: mise run local:update');
    lock_('command', LOCK_SH | LOCK_NB) or fail('an update or a way back works now');
    lock_('keeper', LOCK_EX | LOCK_NB) or fail('Koba works already. To start it again, use: mise run local:restart');
    settings();
    fail('another program uses the port ' . port() . '. Stop it first.') if listens();
    database_there();
    my $look = look($name) // fail("Koba $name cannot read the database.");
    fail("the database is newer than Koba $name. Use: mise run local:back") if @{ $look->{unknown} };
    if (@{ $look->{new} }) {
        # A new database has nothing to save.
        my $file;
        if (sql(database(), "SELECT to_regclass('public.schema_migrations') IS NOT NULL") eq 't') {
            $file = backup($look, 'before') or fail('no backup, so no migration.');
            my ($last, @rest) = history();
            history_put({ %$last, backup => $file, at => strftime('%Y-%m-%d %H:%M:%S', localtime) }, @rest)
                if $last && !$last->{backup};
        }
        my ($good) = release($name, 'Koba.Release.migrate');
        fail('the migration failed.' . ($file ? " The backup is $file" : '')) unless $good;
    }
    unlink path('stopped'), path('koba.pid');
    token();
    unlock('command');
    keep();
}

sub keep {
    my ($pid, $end) = (0, 0);
    my $gone = sub {
        my $limit = time + $_[0];
        while (waitpid($pid, WNOHANG) == 0) { return 0 if time > $limit; sleep 0.02 }
        return 1;
    };
    local @SIG{qw(INT TERM HUP)} = (sub { $end = 1 }) x 3;
    my $finish = sub {
        end_koba($pid, $gone) if $pid;
        unlink path('koba.pid');
        exit 0;
    };
    # A change does not wait for the end of a pause.
    my $pause = sub {
        my ($seconds, $change) = @_;
        my $until = time + $seconds;
        sleep 0.1 while !$end && time < $until && (slurp(path('change')) // '') eq $change;
        $finish->() if $end;
    };

    my $starts = 0;
    while (1) {
        # A change has the lock now, or it must stay stopped.
        while (1) {
            $finish->() if $end;
            last if lock_('change', LOCK_SH | LOCK_NB) && !-e path('stopped');
            unlock('change');
            sleep 0.05;
        }
        my $change = slurp(path('change')) // '';
        my $name = current();
        my $from = time;
        $pid = fork() // fail("no process: $!");
        if (!$pid) {
            # Ctrl-C goes to the keeper, and it stops Koba in order.
            setpgrp(0, 0);
            open(STDIN, '<', '/dev/null');
            $SIG{$_} = 'DEFAULT' for qw(INT TERM HUP);
            # The owner can change them before a restart.
            %settings = ();
            environment($name);
            chdir $folder;
            exec(path('versions', $name, 'bin/koba'), 'start') or POSIX::_exit(127);
        }
        put('koba.pid', "$pid\n");
        unlock('change');
        say_("Koba $name starts");

        while (waitpid($pid, WNOHANG) == 0) { $finish->() if $end; sleep 0.02 }
        my $status = $?;
        $pid = 0;
        unlink path('koba.pid');
        if ((slurp(path('change')) // '') ne $change) { $starts = 0; next }
        if ($status == 0) { say_('Koba ended.'); exit 0 }
        $starts = 0 if time - $from >= $wait{count};
        fail('Koba ended 6 times with an error, so it does not start again.') if ++$starts > 5;
        my $seconds = $wait{pause} * 2**($starts - 1);
        say_("Koba ended with an error. It starts again in $seconds seconds.");
        $pause->($seconds, $change);
    }
}

my $yes = grep { $_ eq '--yes' } @ARGV;
my $safe = grep { $_ eq '--safe' } @ARGV;
my $release = grep { $_ eq '--release' } @ARGV;
my ($command, @words) = grep { $_ ne '--yes' && $_ ne '--safe' && $_ ne '--release' } @ARGV;
$command //= '';
if ($safe && ($yes || $command ne 'update')) { print STDERR $usage; exit 2 }
if ($command eq 'check' && !@words && !$yes) { check() }
elsif ($command eq 'update' && @words <= 1) { update($yes, $safe, $words[0], $release) }
elsif ($command eq 'update-state' && !@words && !$yes) { update_json() }
elsif ($command eq 'start' && !@words && !$yes) { start() }
elsif ($command eq 'restart' && !@words) { restart($yes) }
elsif ($command eq 'back' && !@words) { back($yes) }
elsif ($command eq 'status' && !@words) { status() }
elsif ($command eq 'build' && @words == 1 && !$yes) { build_here(@words) }
elsif ($command eq 'switch' && @words == 1 && !$yes) { switch(@words) }
elsif ($command eq 'running' && !@words && !$yes) { running() }
else { print STDERR $usage; exit 2 }
