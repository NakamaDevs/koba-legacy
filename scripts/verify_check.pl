# Mise owns the dependency order. Each task runs its own fixed check.
use strict;
use warnings;
use JSON::PP;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL LOCK_EX LOCK_NB);

my %commands = (
    'check:stories'    => [[qw(elixir scripts/stories.exs format --check)]],
    'security:secrets' => [[qw(gitleaks git --no-banner --redact=100 .)]],
    'verify:static'    => [[qw(mix format --check-formatted)], [qw(mix compile --warnings-as-errors)]],
    'verify:assets'    => [[qw(mix do tailwind koba + esbuild koba)]],
    'verify:test'      => [[qw(perl scripts/test_run.pl 3)]],
);
my $name = shift // '';
# A person must see at once that a check waits in the line, also when the output goes to a file or a pipe.
$| = 1;
die "Unknown check.\n" unless exists $commands{$name} && !@ARGV;

# Only one complete run of the tests works at a time on one computer, also when a person or an agent starts
# it outside Koba. The others wait here in a line. The lock ends with this process. See #152.
my $lock;
if ($name eq 'verify:test' && !$ENV{KOBA_VERIFY_NO_LOCK}) {
    require Cwd;
    require File::Path;
    my $cache = $ENV{XDG_CACHE_HOME} // ($^O eq 'darwin' ? "$ENV{HOME}/Library/Caches" : "$ENV{HOME}/.cache");
    File::Path::make_path("$cache/koba");
    if (open($lock, '+>>', "$cache/koba/verify.lock")) {
        unless (flock($lock, LOCK_EX | LOCK_NB)) {
            seek($lock, 0, 0);
            my $owner = <$lock> // 'another process';
            chomp $owner;
            print "Another complete check works on this computer: $owner. This one waits in the line.\n";
            my $since = time;
            # The page of Koba shows the line. A file that stays after a stop names a process that is gone.
            my $place = "$cache/koba/verify.line/$$";
            File::Path::make_path("$cache/koba/verify.line");
            if (open(my $note, '>', $place)) {
                print {$note} "process $$ in " . Cwd::getcwd() . "\n";
                close $note;
            }
            my $locked = flock($lock, LOCK_EX);
            unlink $place;
            $locked or die "Cannot wait for the other check.\n";
            print 'The other check ended after ' . (time - $since) . " seconds. This one starts now.\n";
        }
        truncate($lock, 0);
        seek($lock, 0, 0);
        my $old = select($lock); $| = 1; select($old);
        print {$lock} "process $$ in " . Cwd::getcwd() . "\n";
    }
}

my $folder = $ENV{KOBA_VERIFY_RESULTS};
my $revision = $folder ? clean_revision() : '';
$revision = '' if $revision ne ($ENV{KOBA_VERIFY_REVISION} // '');
my $retryable = $name eq 'verify:static' || $name eq 'verify:assets';

# A check that passed for exactly these files does not run again (#153). The content is the tree of Git, and
# it counts only when the worktree is clean. This script reads the tree from Git each time, and the text of
# an agent changes nothing. The records are outside the worktree. A check that is not green writes no record.
# KOBA_VERIFY_FRESH=1 runs the check in each case, for example for a measurement. The scan for secrets reads
# the history and not only the files, so it always runs.
my %kept = map { $_ => 1 } qw(check:stories verify:static verify:assets verify:test);
my $tree = $kept{$name} && !$ENV{KOBA_VERIFY_FRESH} ? clean_tree() : '';
my $proof = $tree ? proof_path($tree) : '';
if ($proof && passed_before($proof, $tree)) {
    print "$name passed for these files before, so it does not run again. Tree: $tree. Record: $proof\n";
    record(1, 0, 0, $revision);
    exit 0;
}

for my $attempt (1, 2) {
    my $start = time;
    my $status = check();
    my $unchanged = $revision && clean_revision() eq $revision;
    record($attempt, $status, time - $start, $unchanged ? $revision : '');
    keep_proof($proof, $tree, time - $start) if $status == 0 && $proof && clean_tree() eq $tree;
    exit $status unless $status == 75 && $retryable && $unchanged && $attempt == 1;
    print "Retry $name once on the same commit.\n";
}

# For priv/work/program.pl: one file for each attempt.
sub record {
    my ($attempt, $status, $seconds, $commit) = @_;
    return unless $folder;
    my $record = encode_json({ name => $name, status => $status, attempt => $attempt,
        seconds => $seconds, commit => $commit });
    sysopen(my $file, "$folder/$name-$attempt.json", O_WRONLY | O_CREAT | O_EXCL, 0600)
        or die "Cannot record this check.\n";
    print {$file} $record or die "Cannot record this check.\n";
    close $file or die "Cannot record this check.\n";
    return;
}

# The tree of the commit, or nothing when a file is changed or new.
sub clean_tree {
    return '' unless clean_revision();
    my $tree = qx(git rev-parse --verify 'HEAD^{tree}' 2>/dev/null);
    return $? || $tree !~ /\A([0-9a-f]{40}(?:[0-9a-f]{24})?)\n\z/ ? '' : $1;
}

sub proof_path {
    my ($tree) = @_;
    require File::Path;
    my $cache = $ENV{XDG_CACHE_HOME} // ($^O eq 'darwin' ? "$ENV{HOME}/Library/Caches" : "$ENV{HOME}/.cache");
    my $records = "$cache/koba/verified";
    eval { File::Path::make_path($records); 1 } or return '';
    (my $file = $name) =~ tr/:/-/;
    return "$records/$tree-$file.json";
}

sub passed_before {
    my ($path, $tree) = @_;
    open(my $file, '<', $path) or return 0;
    local $/;
    my $record = eval { decode_json(scalar <$file>) };
    close $file;
    return ref $record eq 'HASH' && ($record->{name} // '') eq $name && ($record->{tree} // '') eq $tree
        && defined $record->{status} && $record->{status} eq '0';
}

sub keep_proof {
    my ($path, $tree, $seconds) = @_;
    open(my $file, '>', "$path.$$") or return;
    print {$file} encode_json({ name => $name, tree => $tree, status => 0, seconds => $seconds, at => time });
    close $file;
    rename("$path.$$", $path);
    return;
}

sub check {
    for my $command (@{ $commands{$name} }) {
        local $ENV{MIX_ENV} = 'test' if $command->[1] eq 'compile' || $name eq 'verify:assets';
        my $result = system { $command->[0] } @$command;
        return 127 if $result == -1;
        return 128 + ($result & 127) if $result & 127;
        return $result >> 8 if $result;
    }
    return 0;
}

sub clean_revision {
    my $head = qx(git rev-parse --verify HEAD);
    return '' if $? || $head !~ /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\n\z/;
    chomp $head;
    my $changes = qx(git --no-optional-locks status --porcelain -z --untracked-files=all);
    return $? || length($changes) ? '' : $head;
}
