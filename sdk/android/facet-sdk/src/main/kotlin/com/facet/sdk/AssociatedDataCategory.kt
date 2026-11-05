package com.facet.sdk

data class AssociatedDataCategory(
    val name: String,
    val fields: Map<String, Any?>? = null,
    val ref: String? = null,
    /** Set only when it differs from the node's associatedDataScope (several providers on one view). */
    val scope: AssociatedDataScope? = null,
)
