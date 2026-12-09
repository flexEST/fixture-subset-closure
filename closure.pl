#!/usr/bin/env perl
use v5.30;
use strict;
use warnings;
use JSON::PP;

my $json = JSON::PP->new->utf8->canonical;
my $usage = "Usage: perl closure.pl INPUT.json\n";
if (@ARGV == 1 && $ARGV[0] eq '--help') { print $usage; exit 0 }
if (@ARGV != 1) { print STDERR $usage; exit 2 }

sub require_that { my ($ok, $message) = @_; die "$message\n" unless $ok }
sub identifier { defined $_[0] && !ref $_[0] && $_[0] =~ /\A[A-Za-z_][A-Za-z0-9_]*\z/ }
sub scalar_key {
    return 0 if !defined $_[0] || ref $_[0];
    my $encoded = $json->allow_nonref(1)->encode($_[0]);
    return 1 if substr($encoded, 0, 1) eq '"';
    return 0 unless $encoded =~ /\A-?([0-9]+)\z/;
    return length($1) < 16 || (length($1) == 16 && $1 le '9007199254740991');
}
sub tuple { $json->encode($_[0]) }
sub columns {
    my ($cols, $where) = @_;
    require_that(ref($cols) eq 'ARRAY' && @$cols, "$where must be a nonempty array");
    my %seen;
    for my $col (@$cols) {
        require_that(identifier($col), "$where has an invalid column name");
        require_that(!$seen{$col}++, "$where repeats column $col");
    }
}
sub read_project {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "Cannot read input: $!\n";
    local $/;
    my $bytes = <$fh>;
    close $fh;
    my $doc = $json->decode($bytes // '');
    require_that(ref($doc) eq 'HASH' && ref($doc->{tables}) eq 'HASH' && ref($doc->{seeds}) eq 'ARRAY',
        'Expected a tables object and a seeds array');
    return $doc;
}

sub build {
    my ($doc) = @_;
    my $tables = $doc->{tables};
    my (%indices, %links, %include, @pending, @issues);
    for my $name (sort keys %$tables) {
        require_that(identifier($name), 'Invalid table name');
        my $t = $tables->{$name};
        require_that(ref($t) eq 'HASH', "Table $name must be an object");
        columns($t->{primary_key}, "$name primary_key");
        require_that(ref($t->{rows}) eq 'ARRAY', "$name rows must be an array");
        my $fks = exists $t->{foreign_keys} ? $t->{foreign_keys} : [];
        require_that(ref($fks) eq 'ARRAY', "$name foreign_keys must be an array");
        for my $fk (@$fks) {
            require_that(ref($fk) eq 'HASH' && identifier($fk->{table}) && exists $tables->{$fk->{table}},
                "$name foreign key needs a known target table");
            columns($fk->{columns}, "$name foreign key columns");
            my $target = $tables->{$fk->{table}};
            require_that(ref($target) eq 'HASH' && ref($target->{primary_key}) eq 'ARRAY'
                && @{$fk->{columns}} == @{$target->{primary_key}}, "$name foreign key arity mismatch");
        }
        $links{$name} = $fks;
        $indices{$name} = {};
        $include{$name} = {};
        my $rownum = 0;
        for my $row (@{$t->{rows}}) {
            ++$rownum;
            require_that(ref($row) eq 'HASH', "$name row $rownum must be an object");
            my @primary = @{$row}{@{$t->{primary_key}}};
            require_that(!grep(!scalar_key($_), @primary), "$name row $rownum has an invalid primary key");
            my $id = tuple(\@primary);
            require_that(!exists $indices{$name}{$id}, "$name has a duplicate primary key");
            for my $fk (@$fks) {
                for my $column (@{$fk->{columns}}) {
                    require_that(exists $row->{$column}, "$name row $rownum omits foreign-key field $column");
                    require_that(!defined($row->{$column}) || scalar_key($row->{$column}),
                        "$name row $rownum has a non-scalar foreign key");
                }
            }
            $indices{$name}{$id} = $row;
        }
    }
    my $visit = sub {
        my ($table, $key) = @_;
        return if $include{$table}{$key}++;
        push @pending, [$table, $key];
    };
    for my $seed (@{$doc->{seeds}}) {
        require_that(ref($seed) eq 'HASH' && identifier($seed->{table}) && exists $tables->{$seed->{table}},
            'Each seed must identify a known table');
        my ($name, $key) = @{$seed}{qw(table key)};
        require_that(ref($key) eq 'ARRAY' && @$key == @{$tables->{$name}{primary_key}}
            && !grep(!scalar_key($_), @$key), "Invalid seed key for $name");
        my $id = tuple($key);
        if (exists $indices{$name}{$id}) { $visit->($name, $id) }
        else { push @issues, "Missing seed: $name $id" }
    }
    for (my $i = 0; $i < @pending; ++$i) {
        my ($name, $id) = @{$pending[$i]};
        my $row = $indices{$name}{$id};
        for my $fk (@{$links{$name}}) {
            my @values = @{$row}{@{$fk->{columns}}};
            # SQL MATCH SIMPLE: even one explicit null makes the key optional.
            next if grep !defined, @values;
            my ($target, $key) = ($fk->{table}, tuple(\@values));
            if (exists $indices{$target}{$key}) { $visit->($target, $key) }
            else { push @issues, "Missing reference: $name $id -> $target $key" }
        }
    }
    return (undef, \@issues) if @issues;
    my %result = map {
        my $name = $_;
        ($name => { primary_key => $tables->{$name}{primary_key},
                    foreign_keys => $links{$name},
                    rows => [map { $indices{$name}{$_} } sort keys %{$include{$name}}] })
    } sort keys %$tables;
    my @seeds = map { $json->decode($_) } sort keys %{ { map { ($json->encode($_) => 1) } @{$doc->{seeds}} } };
    return ({ tables => \%result, seeds => \@seeds }, []);
}

my ($result, $issues);
eval { ($result, $issues) = build(read_project($ARGV[0])); 1 } or do {
    my $error = $@;
    $error =~ s/\s+\z//;
    print STDERR "Invalid input: $error\n";
    exit 2;
};
binmode STDOUT, ':raw';
binmode STDERR, ':raw';
if (@$issues) {
    my %unique = map { ($_ => 1) } @$issues;
    print STDERR "$_\n" for sort keys %unique;
    exit 1;
}
print $json->pretty->encode($result);
