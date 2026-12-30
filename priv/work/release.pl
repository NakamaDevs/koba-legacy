# Does one part of a release task, in the worktree of the task. See docs/specs/k86-release-in-the-queue.md.
#
#   perl release.pl PART FOLDER     version, check, build, push, publish, or local
#   perl release.pl show FOLDER     only shows the output of a part, for a tab in Rex
#
# FOLDER has input.json and action.sh, and gets result.json. In input.json: the clone, the worktree (`tree`), the
# default branch (`main`), its commit (`base`), the commands of the repository, and after the first part also the
# version commit and the number.
#
# Status 0: done. 12: the default branch changed. 13: a rule of the server forbids it. 14: nothing to release.
# 15: the build is missing. Each other status is a failure. The local update waits here when its command gives
# 10, and the file `waits` says for what. result.json has a text for the owner.
use strict;
use warnings;
use Encode qw(decode encode);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use JSON::PP;
use POSIX qw(strftime);

use constant { CHANGED => 12, REFUSED => 13, NOTHING => 14, NO_BUILD => 15, NOT_NOW => 10, MISSING => 11 };

$| = 1;
my $json = JSON::PP->new->ascii->canonical;
my ($part, $folder) = @ARGV;
my %parts = (version => \&version, check => \&check, build => \&build, push => \&push_, publish => \&publish,
    local => \&local_, show => \&show);
die "Usage: release.pl PART FOLDER\n" unless $parts{ $part // '' } && -d ($folder // '');
if ($part eq 'show') { show(); exit 0 }

my $input = decode_json(slurp("$folder/input.json"));
my ($clone, $tree, $main, $base, $commands) = @$input{qw(clone tree main base commands)};
my ($commit, $number) = @$input{qw(commit version)};
# A new worktree has files of mise that nobody trusted yet, and nobody can answer here.
@ENV{qw(MISE_TRUSTED_CONFIG_PATHS MISE_YES NO_COLOR GIT_TERMINAL_PROMPT)} = ($tree, 1, 1, 0);
$ENV{SSH_ASKPASS_REQUIRE} = 'never';
# action.sh asks gh for the token of this account.
$ENV{KOBA_GITHUB_ACCOUNT} = $input->{github_account} // '';
if ($part ne 'version') {
    worktree($commit) unless -e "$tree/.git";
    chdir $tree or finish(1, 'The worktree of the release is missing.');
    @ENV{qw(KOBA_COMMIT KOBA_VERSION)} = ($commit, $number);
}
$parts{$part}->();

## The parts

sub version {
    worktree($base);
    chdir $tree or finish(1, 'Koba could not make the worktree of the release.');
    finish(1, 'This repository has no CHANGELOG.md.') unless -f 'CHANGELOG.md' && !-l 'CHANGELOG.md';
    my ($before, $new, $after) = slurp('CHANGELOG.md')
        =~ /\A((?:.*?\n)?\#\#[ \t]+\[?unreleased\]?[^\n]*\n)(.*?)((?:^\#\#[ \t].*)?)\z/msi
        or finish(1, 'CHANGELOG.md has no part `## [Unreleased]`.');
    finish(NOTHING, 'Nothing to release. The changelog has no line that is in no version.')
        unless $new =~ /^\s*[-*]\s+\S/m;

    my @files = @{ $commands->{version} };
    my %now = map { $_ => number_in($_) } @files;
    my %numbers = map { $_ => 1 } values %now;
    finish(1, 'The files with the version have different numbers: ' . join(', ', map { "$_ has $now{$_}" } @files))
        if keys %numbers > 1;
    my $old = $now{ $files[0] };
    my ($first, $second, $third) = split /\./, $old;
    # A heading without a line under it does not count.
    my %has;
    for (split /^\#\#\#[ \t]+/m, $new) {
        my ($name, $text) = split /\n/, $_, 2;
        $name =~ s/\s+\z//;
        $has{ lc $name } = 1 if ($text // '') =~ /^\s*[-*]\s+\S/m;
    }
    $number = $has{removed} && $first > 0 ? ($first + 1) . '.0.0'
        : $has{added} ? "$first." . ($second + 1) . '.0' : "$first.$second." . ($third + 1);

    my ($status, $tags) = output('git', 'ls-remote', 'origin', "refs/tags/v$number");
    finish(1, 'Git could not read the tags of the server.') if $status;
    finish(1, "The server already has the tag v$number, so the files have a wrong version.") if $tags =~ /\S/;

    $new =~ s/\A\s+|\s+\z//g;
    $before =~ s/\s+\z//;
    my $title = "## [$number] - " . strftime('%Y-%m-%d', localtime);
    save('CHANGELOG.md', "$before\n\n$title\n\n$new\n" . (length $after ? "\n$after" : ''));
    for my $file (@files) {
        my $text = slurp($file);
        my $at = place($text);
        substr($text, $at->[0], $at->[1]) = $number;
        save($file, $text);
    }
    run('git', 'add', '--', 'CHANGELOG.md', @files) == 0
        && run('git', 'commit', '-q', '-m', "chore: release $number") == 0
        or finish(1, 'Git could not make the version commit.');
    (undef, $commit) = output('git', 'rev-parse', 'HEAD');
    print "$old becomes $number in $commit\n";
    finish(0, "Version $number, after $old.", commit => $commit, version => $number, notes => "$new\n");
}

sub check { command('check', 'The check') }
sub build { command('build', 'The build') }

# The tree must have exactly the commit before and after the command.
sub command {
    my ($name, $title) = @_;
    same() or finish(1, 'The worktree of the release has other files than its commit.');
    my $status = repository($name);
    finish(1, "$title failed with status $status. Nothing is public, and the local version did not change.")
        if $status;
    same() or finish(1, "$title changed files of the repository, so it was not for the version commit.");
    finish(0, "$title is good.");
}

sub push_ {
    my $status = action('push-version', $main, $number);
    finish(0, "The server has the commit and the tag v$number.") if !$status;
    finish(CHANGED, "$main changed on the server before the push, so nothing is public.") if $status == CHANGED;
    finish(REFUSED, 'A rule of the server or of the repository does not permit the push. Nothing is public.')
        if $status == REFUSED;
    # Git can lose the connection after the server took both, so this does not say what the server has.
    finish(1, 'The push failed. "Try again" first looks if the server has the commit and the tag.');
}

sub publish {
    save("$folder/notes.md", $input->{notes});
    action('publish', $main, $number, "$folder/notes.md")
        and finish(1, "The commit and the tag v$number are public, but GitHub did not make the release.");
    finish(0, "The release v$number is on GitHub.");
}

sub local_ {
    my $old = running();
    finish(0, "The local version is $number.") if $old eq $number;
    finish(1, "The release v$number is public. No local version answers, so Koba changed nothing. Start it first.")
        if $old eq '';
    my $status;
    while (1) {
        ($status, my $text) = repository('update');
        last if $status != NOT_NOW;
        $text = line($text);
        save("$folder/waits", length $text ? $text : 'The local version cannot change now.');
        sleep_($ENV{KOBA_PAUSE} // 60);
    }
    unlink "$folder/waits";
    my $now = running();
    # The program can need a moment for its first answer.
    for (1 .. 5) { last if $status || $now ne ''; sleep_($ENV{KOBA_PAUSE} // 2); $now = running() }
    finish(0, "The local version is $number.") if $now eq $number;
    finish(NO_BUILD, "The release v$number is public. Its build is missing, and version $old still works.")
        if $status == MISSING && $now eq $old;
    finish(1, "The release v$number is public, but the local update failed. Version $old works.") if $now eq $old;

    my $why = $now eq '' ? 'no version answered' : "version $now answered";
    print "After the update, $why. Koba goes back.\n";
    my $back = repository('back');
    $now = running();
    finish(1, "The release v$number is public. After the local update, $why. Koba went back, and version $old works.")
        if $now eq $old;
    finish(1, 'The way back also failed. ' . ($now eq '' ? 'No local version works now.' : "Version $now works now.")
        . " The release v$number is public. The version before was $old, and the way back ended with status $back.");
}

# Only the number of the version that answers, or an empty text.
sub running {
    my ($status, $text) = output('sh', '-c', $commands->{running});
    my ($found) = $text =~ /\A\s*v?(\S+)\s*\z/;
    return $status || !defined $found ? '' : $found;
}

## The worktree and the files

sub worktree {
    my ($to) = @_;
    output('git', '-C', $clone, 'worktree', 'remove', '--force', '--force', $tree);
    output('git', '-C', $clone, 'worktree', 'prune');
    make_path(dirname($tree));
    run('git', '-C', $clone, 'worktree', 'add', '-q', '--detach', $tree, $to) == 0
        or finish(1, 'Git could not make the worktree of the release.');
    return;
}

sub same {
    my (undef, $head) = output('git', 'rev-parse', 'HEAD');
    my ($status, $changed) = output('git', '--no-optional-locks', 'status', '--porcelain', '--untracked-files=no');
    return $head eq $commit && !$status && $changed eq '';
}

# The place of the first number that belongs to the word "version", or of a number that is alone in the file.
sub place {
    my ($text) = @_;
    return [$-[1], $+[1] - $-[1]] if $text =~ /\A\s*v?(\d+\.\d+\.\d+)\s*\z/;
    return [$-[1], $+[1] - $-[1]] if $text =~ /\bversion\b["']?\s*[:=]?\s*["']?v?(\d+\.\d+\.\d+)/i;
    return;
}

sub number_in {
    my ($file) = @_;
    finish(1, "The file $file for the version is missing.") unless -f $file && !-l $file;
    my $text = slurp($file);
    my $at = place($text) or finish(1, "The file $file has no version such as 1.2.3.");
    return substr $text, $at->[0], $at->[1];
}

## Programs

sub action { return run('sh', "$folder/action.sh", @_) }

# A command of the repository. Its output goes to the log, and its last part also comes back.
sub repository {
    my ($name) = @_;
    print "Koba runs: $commands->{$name}\n";
    my $pid = open(my $out, '-|') // return (127, '');
    if (!$pid) {
        open(STDERR, '>&', \*STDOUT);
        exec('nice', '-n', '10', 'sh', '-c', $commands->{$name}) or POSIX::_exit(127);
    }
    my $kept = '';
    while (sysread $out, my $text, 8192) {
        print $text;
        $kept .= $text;
        $kept = substr($kept, -2000) if length $kept > 2000;
    }
    close $out;
    my $status = $? & 127 ? 128 + ($? & 127) : $? >> 8;
    return wantarray ? ($status, $kept) : $status;
}

sub run {
    my $status = system { $_[0] } @_;
    return $status == -1 ? 127 : $status & 127 ? 128 + ($status & 127) : $status >> 8;
}

sub output {
    my @command = @_;
    my $pid = open(my $out, '-|') // return (127, '');
    if (!$pid) {
        open(STDERR, '>', '/dev/null');
        exec { $command[0] } @command or POSIX::_exit(127);
    }
    my $text = do { local $/; <$out> } // '';
    close $out;
    $text =~ s/\s+\z//;
    return ($? & 127 ? 128 + ($? & 127) : $? >> 8, $text);
}

## The end, and the tab

sub finish {
    my ($status, $text, %more) = @_;
    print "$text\n";
    # The texts of the files are bytes, and JSON needs characters.
    $_ = decode('UTF-8', $_) for $text, values %more;
    save("$folder/result.json", $json->encode({ %more, base => $base, commands => $commands, text => $text }));
    exit $status;
}

# Koba ends the program of the part, and this only reads. So the owner can close the tab.
sub show {
    my $at = 0;
    while (1) {
        my $ended = -e "$folder/status";
        if (open(my $in, '<:raw', "$folder/output")) {
            seek $in, $at, 0;
            while (sysread $in, my $text, 65_536) { print $text; $at += length $text }
        }
        last if $ended;
        sleep_(0.3);
    }
    return;
}

sub sleep_ { select(undef, undef, undef, $_[0]); return }

# The end of a text in one line.
sub line {
    my ($text) = @_;
    $text =~ s/\s+/ /g;
    $text =~ s/\A | \z//g;
    return length $text > 600 ? '...' . substr($text, -597) : $text;
}

sub slurp {
    open(my $in, '<:raw', $_[0]) or die "Koba cannot read $_[0]\n";
    local $/;
    return scalar(<$in>) // '';
}

sub save {
    my ($path, $text) = @_;
    # The notes come from JSON as characters.
    $text = encode('UTF-8', $text) if utf8::is_utf8($text);
    my @stat = stat $path;
    open(my $out, '>:raw', "$path.koba-new") or die "Koba cannot write $path\n";
    print $out $text;
    close $out or die "Koba cannot write $path\n";
    chmod $stat[2] & 0777, "$path.koba-new" if @stat;
    rename("$path.koba-new", $path) or die "Koba cannot write $path\n";
    return;
}
