#!/usr/bin/env perl
use strict;
use warnings;
use Text::ParseWords qw(shellwords);
use Cwd qw(abs_path getcwd);

die "Usage: $0 <runner-script>\n" unless @ARGV == 1;
open my $fh, '<', $ARGV[0] or die "Cannot open '$ARGV[0]': $!\n";

# Resolve symlinks of the existing prefix and append the non-existing tail (realpath -m).
sub realpath_m {
    my ($p) = @_;
    $p = getcwd() . "/$p" unless $p =~ m{^/};
    my @parts = grep { $_ ne '' && $_ ne '.' } split m{/+}, $p;
    my @tail;
    while (@parts) {
        my $cand = '/' . join('/', @parts);
        my $real = abs_path($cand);
        if (defined $real) {
            $cand = $real;
            for my $seg (@tail) {
                if ($seg eq '..') {
                    $cand =~ s{/[^/]+$}{} unless $cand eq '/';
                } else {
                    $cand = ($cand eq '/' ? '' : $cand) . "/$seg";
                }
            }
            return $cand || '/';
        }
        unshift @tail, pop @parts;
    }
    my $cand = '/';
    for my $seg (@tail) {
        if ($seg eq '..') {
            $cand =~ s{/[^/]+$}{} unless $cand eq '/';
        } else {
            $cand = ($cand eq '/' ? '' : $cand) . "/$seg";
        }
    }
    return $cand || '/';
}

sub parse_mode {
    my ($s) = @_;
    return oct($s) if $s =~ /^[0-7]+$/;
    my $m = 0777;
    my %who_mask = (u => 04700, g => 02070, o => 01007, a => 07777);
    my %rwx_bits = (r => 0444, w => 0222, x => 0111, X => 0111);
    for my $clause (split /,/, $s) {
        die "Invalid mode '$s'\n" unless $clause =~ /^([ugoa]*)([=+-])([rwxXst]*)$/;
        my ($who, $op, $perms) = ($1 || 'a', $2, $3);
        my $wmask = 0;
        $wmask |= $who_mask{$_} for split //, $who;
        my $bits = 0;
        for my $p (split //, $perms) {
            if (exists $rwx_bits{$p}) {
                $bits |= ($rwx_bits{$p} & $wmask);
            } elsif ($p eq 's') {
                $bits |= (04000 & $wmask) | (02000 & $wmask);
            } elsif ($p eq 't') {
                $bits |= (01000 & $wmask);
            }
        }
        if ($op eq '=') {
            $m = ($m & ~$wmask) | $bits;
        } elsif ($op eq '+') {
            $m |= $bits;
        } elsif ($op eq '-') {
            $m &= ~$bits;
        }
    }
    return $m;
}

my $status = 0;
while (my $line = <$fh>) {
    chomp $line;
    my @words = shellwords($line);
    next unless @words && $words[0] =~ /-persistence-create-directories$/;
    if (@words != 7) {
        warn "Error: expected 6 args, got " . (@words - 1) . "\n";
        $status = 1;
        next;
    }
    my (undef, $sourceBase, $target, $user, $group, $mode, undef) = @words;

    my $uid = ($user =~ /^\d+$/) ? $user : getpwnam($user);
    my $gid = ($group =~ /^\d+$/) ? $group : getgrnam($group);
    if (!defined $uid || !defined $gid) {
        warn "Error: unknown user '$user' or group '$group' for '$target'\n";
        $status = 1;
        next;
    }

    my $parsed_mode = eval { parse_mode($mode) };
    if ($@) {
        warn "Error: $@";
        $status = 1;
        next;
    }

    my $realSource = realpath_m("$sourceBase$target");
    if (!-d $realSource) {
        printf "Warning: Source directory '%s' does not exist; it will be created for you with the following permissions: owner: '%s:%s', mode: '%s'.\n",
            $realSource, $user, $group, $mode;
        if (!mkdir($realSource, $parsed_mode) || !chmod($parsed_mode, $realSource) || !chown($uid, $gid, $realSource)) {
            warn "Error creating source '$realSource': $!\n";
            $status = 1;
            next;
        }
    }

    if (length $sourceBase) {
        if (!-d $target && !mkdir($target)) {
            warn "Error creating target '$target': $!\n";
            $status = 1;
            next;
        }
        my @st = stat($realSource);
        if (!@st) {
            warn "Error stating '$realSource': $!\n";
            $status = 1;
            next;
        }
        my ($suid, $sgid, $smode) = ($st[4], $st[5], $st[2] & 07777);
        if (!chown($suid, $sgid, $target) || !chmod($smode, $target)) {
            warn "Error syncing permissions to '$target': $!\n";
            $status = 1;
            next;
        }
    }
}
close $fh;
exit $status;
