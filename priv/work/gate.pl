# Checks the evidence, and then does one action: a push, a merge, a release, or a deployment.
# See decisions 15 to 20 of docs/specs/k23-steps-to-the-end.md. It runs in the worktree.
#
#   perl gate.pl review BASE                       the digest of each changed file, for a review
#   perl gate.pl check INPUT PROOF -- ACTION...    the check, and then the action
#
# Status 0: the action is done. 3: a condition is missing, and PROOF says which one. 4: the action
# failed. The action gets the exact commit in KOBA_COMMIT. KOBA_ACTION has the name of the action.
#
# BASE is a branch of the server. The change starts at the newest commit that this branch shares with
# it. After a push, the work that is already there does not count again. See decisions 1 to 7 and 14 to
# 16 of docs/specs/k28-ask-at-once.md.
use strict;
use warnings;
use Encode qw(decode);
use JSON::PP;
use Digest::SHA qw(sha1_hex);

my $json = JSON::PP->new->ascii->canonical;
my ($word, @rest) = @ARGV;
if (($word // '') eq 'review' && @rest == 1) {
    my $from = base(@rest);
    print $json->encode({ commit => one('rev-parse', 'HEAD'), files => digests($from), lines => lines($from) }),
        "\n";
    exit 0;
}
my ($input_file, $proof_file, $dash, @action) = @rest;
die "Usage: gate.pl check INPUT PROOF -- ACTION...\n"
    unless ($word // '') eq 'check' && ($dash // '') eq '--' && @action;

my $input = decode_json(slurp($input_file));
my $commit = one('rev-parse', 'HEAD');
die "The input has no base\n" unless $input->{base};
my $base = base($input->{base});
if (defined $ENV{KOBA_ACTION}) { utf8::decode($input->{action} = $ENV{KOBA_ACTION}) }
# The files that control the checks or the agents. A change of them could make each other check
# worthless, so a decision of an agent does not permit it.
my $rule = qr{(?:\A|/)\.koba/|\A\.github/|(?:\A|/)\.?mise(?:\.[\w.]+)?\.toml\z|(?:\A|/)\.?mise(?:/|-tasks/)};
# The words of a migration that only makes new things. See `only_new_things`.
my %makes = map { $_ => 1 } qw(def do end change up create table index unique_index constraint add timestamps
    references fragment true false nil);
my %planned = map { $_ => 1 } @{ $input->{planned} // [] };
my (@conditions, $control, $permitted, $results, $accepted, @by_hand);
control();
criteria();
closes();
checks();
review();
scope();
data();
# The last one, so that the owner answers when nothing else can change the files.
results();

# This yes of the owner is for one action and one commit. It never covers a changed file, and a control
# file has its own yes.
my $yes = $input->{owner_yes} // {};
my $covered = ($yes->{action} // '') eq $input->{action} && ($yes->{commit} // '') eq $commit;
my @missing = grep { !$_->{ok} && !($covered && $_->{name} !~ /\A(?:clean|control)\z/) } @conditions;

# The checks can take time, so look again directly before the action.
push @missing, { name => 'clean', ok => JSON::PP::false, step => 8,
    text => 'A file or the commit changed during the check' }
    if !@missing && (one('rev-parse', 'HEAD') ne $commit || dirty());

my %proof = (
    action => $input->{action}, commit => $commit, base => $base, at => time,
    conditions => \@conditions, missing => \@missing,
    files => digests($base), lines => lines($base), $control ? (control => $control) : (),
    $results ? (results => $results) : (),
    owner => $covered || $permitted || $accepted ? JSON::PP::true : JSON::PP::false,
    result => @missing ? 'missing' : 'started',
);
save();
exit 3 if @missing;

$ENV{KOBA_COMMIT} = $commit;
my $status = system { $action[0] } @action;
$proof{status} = $status == -1 ? 127 : $status & 127 ? 128 + ($status & 127) : $status >> 8;
$proof{result} = $proof{status} ? 'failed' : 'done';
save();
exit($proof{status} ? 4 : 0);

# Only the owner can permit a control file outside the plan, so this names no step. The yes is for exactly
# these files with exactly these digests.
sub control {
    my $digests = digests($base);
    my %outside = map { $_ => $digests->{$_} } grep { $_ =~ $rule && !$planned{$_} } keys %$digests;
    my @files = sort keys %outside;
    return ok('control', []) unless @files;
    my $yes = $input->{owner_control} // {};
    $permitted = keys %$yes == @files && !grep { ($yes->{$_} // '') ne $outside{$_} } @files;
    return ok('control', [map { "$_: the yes of the owner" } @files]) if $permitted;
    $control = { files => \%outside, difference(@files) };
    return ask('control', 'control_file', 'A control file is not in the plan: ' . join(', ', @files));
}

# What the owner reads: at most 400 lines and 40,000 bytes. `--text` also shows a file that an attribute
# of the repository hides.
sub difference {
    my @lines = git('diff', '--no-color', '--no-ext-diff', '--no-textconv', '--no-renames', '--text',
        "$base...$commit", '--', map { ":(literal)$_" } @_);
    my $cut = @lines > 400;
    my $text = join "\n", $cut ? @lines[0 .. 399] : @lines;
    if (length $text > 40_000) {
        $cut = 1;
        $text = substr $text, 0, 40_000;
        $text =~ s/\n[^\n]*\z//;
    }
    return (diff => decode('UTF-8', $text), cut => $cut ? JSON::PP::true : JSON::PP::false);
}

# Each criterion has a test in this commit with its identifier, a task of the repository that passes
# now, or a result of the owner. What a model checked by hand is only for the owner, in `results`.
sub criteria {
    my @criteria = @{ $input->{criteria} // [] };
    # The others wait for the released system, and step 19 looks at them.
    return missing('criteria', 3, 'Step 3 has no criterion')
        unless @criteria || @{ $input->{after_release} // [] };
    my $results = $input->{owner_results} // {};
    my (@proofs, @without);
    for my $criterion (@criteria) {
        my $id = $criterion->{id};
        my $found = $results->{$id};
        for my $evidence (grep { ($_->{criterion} // '') eq $id } @{ $input->{evidence} // [] }) {
            last if $found;
            my ($test, $command) = @$evidence{qw(test command)};
            if (defined $test) {
                my $text = join "\n", git('show', "$commit:$test");
                $found = $test if $text =~ /(?<![\w.-])\Q$id\E(?![\w-])/;
            }
            elsif (defined $command) { $found = $command if task($command) }
        }
        # The newest one, because a later step can check again.
        my ($checked) = $found ? () : map { $_->{checked} }
            grep { ($_->{criterion} // '') eq $id && defined $_->{checked} } reverse @{ $input->{evidence} // [] };
        if ($found) { push @proofs, { criterion => $id, evidence => $found } }
        elsif (defined $checked) { push @by_hand, { id => $id, text => $criterion->{text}, checked => $checked } }
        else { push @without, $id }
    }
    return missing('criteria', 7, 'No evidence for ' . join(', ', @without)) if @without;
    return ok('criteria', \@proofs);
}

# While a criterion waits for the released system, no commit may close the ticket, because a push would then
# say that it is done. GitHub knows these nine words, with a colon or without it. See decision 12 of
# docs/specs/k90-one-true-state.md.
sub closes {
    return unless @{ $input->{after_release} // [] };
    my $ticket = quotemeta(ref $input->{ticket} ? $input->{ticket}{number} : $input->{ticket});
    my $name = $ticket =~ /\A\d+\z/ ? qr{(?:[\w./:-]*(?:\#|/issues/)|GH-)$ticket} : qr/$ticket/;
    my $text = join "\n", git('log', '--format=%B', "$base..$commit");
    return ok('closes', []) unless $text =~ /\b((?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b:?\s+$name)(?![\w-])/i;
    return missing('closes', 8, qq{A commit says "$1", but a criterion of the ticket waits for the release. }
        . 'Use Refs');
}

# No test can prove these criteria, so only the owner can accept them. The yes is for exactly these
# results and these files. A release can still change its version files. See docs/specs/k42-no-loop.md.
sub results {
    return unless @by_hand;
    my ($now, $yes) = (digests($base), $input->{owner_accepted} // {});
    my ($then, $pushed) = ($yes->{files} // {}, $input->{pushed} // []);
    my %version = map { $_ => 1 } @{ $input->{version_files} // [] };
    my @changed = grep {
        my $file = $_;
        !$version{$file} && ($now->{$file} // '') ne ($then->{$file} // '')
            && ($now->{$file} || !grep { ($_->{$file} // '') eq $then->{$file} } @$pushed)
    } keys %{ { %$now, %$then } };
    my %seen = map { $json->encode($_) => 1 } @{ $yes->{criteria} // [] };
    $accepted = !@changed && !grep { !$seen{ $json->encode($_) } } @by_hand;
    return ok('results', [map { "$_->{id}: the yes of the owner" } @by_hand]) if $accepted;
    $results = { criteria => \@by_hand, files => $now };
    my $count = @by_hand == 1 ? '1 point' : @by_hand . ' points';
    return ask('results', 'results_by_hand', "The agent checked $count by hand, because no test can prove it");
}

# The command is from a model, and this program has more rights than the model. So only a task of the
# repository runs, without a shell, and never one that acts outside the worktree.
sub task {
    my ($command) = @_;
    my @words = split ' ', $command;
    return 0 unless @words >= 3 && $words[0] eq 'mise' && $words[1] eq 'run';
    return 0 if grep { !m{\A[A-Za-z0-9_./:=\@-]+\z} } @words;
    return 0 if $words[2] =~ /\A-/ || $command =~ /deploy|release|publish|push|merge/i;
    return 0 if grep { index($_, $words[2]) >= 0 } @{ $input->{action_programs} // [] };
    my $pid = fork() // return 0;
    if (!$pid) {
        open(STDOUT, '>', '/dev/null');
        open(STDERR, '>', '/dev/null');
        exec { $words[0] } @words or exit 127;
    }
    waitpid($pid, 0);
    return $? == 0;
}

sub checks {
    my $checks = $input->{checks};
    return dirty()
        ? missing('clean', 8, 'The worktree has a change that is not in the commit')
        : ask('checks', 'release_without_evidence', 'This repository has no checks')
        if $checks && $checks->{none};
    return missing('clean', 8, 'The worktree has a change that is not in the commit') if dirty();
    return missing('checks', 9, 'The checks did not run') unless $checks;
    return missing('checks', 9, "The checks ran on $checks->{commit}, and the branch is at $commit")
        if ($checks->{commit} // '') ne $commit;
    return missing('checks', 9, 'A file changed during the checks') unless $checks->{clean};
    return missing('checks', 9, 'A check failed') unless $checks->{passed};
    return ok('checks', $checks->{names} // []);
}

sub review {
    my $review = $input->{review} or return missing('review', 10, 'No review of this change');
    my @open = map { $_->{text} } grep { $_->{open} } @{ $review->{findings} // [] };
    return missing('review', 11, 'An open finding: ' . join('; ', @open)) if @open;

    # Only the version files of a release can differ from what the reviewer read. A file that is not
    # in the change any more is good when an earlier action pushed what the reviewer read.
    my %version = map { $_ => 1 } @{ $input->{version_files} // [] };
    my ($now, $then) = (digests($base), $review->{files} // {});
    my %all = (%$now, %$then);
    my $pushed = $input->{pushed} // [];
    my @changed = grep {
        my $file = $_;
        !$version{$file} && ($now->{$file} // '') ne ($then->{$file} // '')
            && ($now->{$file} || !grep { ($_->{$file} // '') eq $then->{$file} } @$pushed)
    } sort keys %all;
    return missing('review', 10, 'Changed after the review: ' . join(', ', @changed)) if @changed;
    return ok('review', [$review->{commit} // $commit]);
}

sub scope {
    my %decided = map { $_ => 1 } @{ $input->{decided} // [] }, @{ $input->{version_files} // [] };
    # `control` has the control files.
    my @outside = grep { !$planned{$_} && !$decided{$_} && $_ !~ $rule } sort keys %{ digests($base) };
    return missing('scope', 11, 'Not in the plan: ' . join(', ', @outside)) if @outside;

    my $ticket = ref $input->{ticket} ? $input->{ticket}{number} : $input->{ticket};
    my %other;
    for my $line (git('log', '--format=%B', "$base..$commit")) {
        while ($line =~ /\b(?:Refs|Fixes|Closes|Resolves):?\s+#?([A-Za-z]+-\d+|\d+)\b/gi) {
            $other{$1} = 1 if uc $1 ne uc $ticket;
        }
    }
    return missing('scope', 11, 'A commit of another ticket: ' . join(', ', sort keys %other)) if %other;
    return ok('scope', [sort keys %{ digests($base) }]);
}

sub data {
    # The change is on the main branch, so the difference does not show it any more.
    return ask('data', 'destroys_data', 'An earlier push of this ticket removed data without a way back')
        if $input->{data_before};
    my $data = ($input->{review} // {})->{data} // {};
    my $back = ($data->{way_back} // '') =~ /\S/;
    return ok('data', [$data->{way_back}]) if $back;
    return ask('data', 'destroys_data', 'The change destroys data, and the review has no way back')
        if $data->{destroys};
    my @removes;
    for my $file (grep { /migrat/i } sort keys %{ digests($base) }) {
        my $added = join "\n", map { /^\+(?!\+\+)(.*)/ ? $1 : () }
            git('diff', '--no-color', '--no-ext-diff', "$base...$commit", '--', ":(literal)$file");
        # This option of a new table removes nothing now. The space keeps the words on its two sides apart.
        $added =~ s/\bon_delete:[ \t\n]*:delete_all(?![A-Za-z0-9_?!@])/ /g if only_new_things($file);
        push @removes, $file if $added =~ /\b(?:drop|remove|delete|truncate|delete_all)\b/i;
    }
    return ask('data', 'destroys_data', 'Removes data without a way back: ' . join(', ', @removes))
        if @removes;
    return ok('data', []);
}

# Yes only for a new migration of Ecto that this program can read completely, and that only makes new things.
# It reads the text one time, from left to right. Each part that it does not know means no, so `alter`,
# `execute`, `|>`, a heredoc, and `#{}` need no rule. See docs/specs/k35-new-tables-lose-no-data.md.
sub only_new_things {
    my ($file) = @_;
    return 0 unless grep { $_ eq $file }
        git('diff', '--name-only', '--no-renames', '--diff-filter=A', '-z', "$base...$commit");
    my $text = join "\n", git('cat-file', 'blob', "$commit:$file");
    my $name = qr/[a-z_][A-Za-z0-9_]*+(?![?!:@])/;
    my (%defined, %called);
    return 0 unless $text =~ /\Adefmodule [A-Za-z0-9_.]+ do\n\s*use Ecto\.Migration[ \t]*(?:\n|\z)/gc;
    while ($text !~ /\G\z/gc) {
        next if $text =~ /\G(?:[ \t\n]+|#[^\n]*)/gc;
        return 0 if $text =~ /\G"""/gc;
        next if $text =~ /\G"(?:[^"\\\n#]|#(?!\{))*"/gc;
        # An atom, the name of an option, a number, or a sign.
        next if $text =~ /\G:[a-z_][A-Za-z0-9_]*+(?![?!@])/gc;
        next if $text =~ /\G[a-z_][A-Za-z0-9_]*+:(?=[ \t\n])/gc;
        next if $text =~ /\G[0-9][0-9_]*+(?:\.[0-9]++)?(?![A-Za-z0-9_.])/gc;
        next if $text =~ /\G(?:[()\[\]{},]|%\{)/gc;
        # A private function without arguments. Its text is in this file, so the loop reads it too.
        if ($text =~ /\Gdefp[ \t]+($name)(?:\(\))?(?:[ \t]+do(?![A-Za-z0-9_?!:@])|,[ \t\n]+do:(?=[ \t\n]))/gc) {
            $defined{$1} = 1;
            next;
        }
        return 0 unless $text =~ /\G($name)/gc;
        next if $makes{$1};
        # Without arguments, because the file can define `execute` and also call `execute "SQL"` of Ecto.
        $called{$1} = 1;
        return 0 unless $text =~ /\G(?:\(\))?[ \t]*(?=[,)\n]|\z)/gc;
    }
    return !grep { !$defined{$_} } keys %called;
}

sub ok { push @conditions, { name => $_[0], ok => JSON::PP::true, evidence => $_[1] }; return }

sub missing {
    push @conditions, { name => $_[0], ok => JSON::PP::false, step => $_[1], text => $_[2] };
    return;
}

# No step can correct this, so only the owner can say yes.
sub ask {
    push @conditions, { name => $_[0], ok => JSON::PP::false, reason => $_[1], text => $_[2] };
    return;
}

# One digest for each changed file, without the numbers of the lines. It stays the same on a new base,
# as the patch ID of Git. The patch ID is for the whole change, so it cannot leave out a version file.
my %digests;
sub digests {
    my ($from) = @_;
    return $digests{$from} //= do {
        my %found;
        for my $file (git('diff', '--name-only', '--no-renames', '-z', "$from...HEAD")) {
            my @lines = git('diff', '--no-color', '--no-ext-diff', '--no-textconv', '--no-renames',
                '--binary', "$from...HEAD", '--', ":(literal)$file");
            s/^@@ .*? @@.*/@@/ for @lines;
            $found{$file} = sha1_hex(join "\n", grep { !/^index / } @lines);
        }
        \%found;
    };
}

# The added and the removed lines of each changed file, for the same commit as the digests. A binary file
# has no lines. See docs/specs/k88-look-for-what-can-go.md.
sub lines {
    my ($from) = @_;
    my %found;
    my @parts = git('diff', '--numstat', '--no-renames', '--no-ext-diff', '--no-textconv', '-z', "$from...HEAD");
    for my $part (@parts) {
        my ($added, $removed, $file) = split /\t/, $part, 3;
        next unless defined $file && length $file;
        $found{$file} = [map { /\A\d+\z/ ? $_ + 0 : 0 } $added, $removed];
    }
    return \%found;
}

sub base {
    my ($ref) = @_;
    return one('merge-base', $ref, 'HEAD');
}

sub dirty { return scalar(my @lines = git('status', '--porcelain')) }
sub one { return (git(@_))[0] // die "Git failed: @_\n" }

# With -z the names end with a zero character, so that Git does not change them.
sub git {
    my @words = @_;
    my $zero = grep { $_ eq '-z' } @words;
    my $pid = open(my $out, '-|') // die "Koba could not start Git\n";
    if (!$pid) {
        open(STDERR, '>', '/dev/null');
        exec('git', '--no-optional-locks', @words) or exit 127;
    }
    my $text = do { local $/; <$out> } // '';
    close $out;
    return split($zero ? qr/\0/ : qr/\n/, $text);
}

sub save {
    open(my $out, '>', "$proof_file.new") or die "Koba cannot write $proof_file\n";
    print $out $json->encode(\%proof), "\n";
    close $out or die "Koba cannot write $proof_file\n";
    rename("$proof_file.new", $proof_file) or die "Koba cannot write $proof_file\n";
    return;
}

sub slurp {
    open(my $in, '<:raw', $_[0]) or die "Koba cannot read $_[0]\n";
    local $/;
    return scalar <$in>;
}
