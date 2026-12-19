// Package migrations holds the SQL schema migrations, embedded into the binary.
//
// Rules (expand/contract): a migration must keep the previous release working.
// Add columns and tables first (expand), switch the code in a later release, remove the old
// shape only when no running release uses it (contract). Never rename or drop in one step.
// Files are applied in lexical order, each one exactly once, inside a transaction.
//
// 0002-0004 renamed orders.customer_email to orders.email in three releases (drill 4); 0004 is
// the contract step, after which R2 is the oldest valid rollback target.
package migrations

import "embed"

//go:embed *.sql
var FS embed.FS
